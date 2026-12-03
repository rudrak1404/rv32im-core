#!/usr/bin/env python3
"""Power of the routed netlist from CoreMark's real switching activity.

1. Run CoreMark built with -DPOWER_WINDOW on the gate-level simulator built
   with --trace-saif; tb_top +dump_window records the DUT's activity for the
   timed part of the benchmark only and ends the run there.
2. Run scripts/power.tcl in the ORFS container: report_power on the routed
   design (with its parasitics) with the default activity and with the SAIF.
3. Write a report: total power and its groups for both, the cycles in the
   window, and the energy per CoreMark iteration (power x window time /
   iterations) at the given clock period.

Usage:
  power_run.py --sim <Vtb_top> --elf <elf> --work <dir under pnr_dir>
               --pnr-dir <dir mounted at /work> --image <docker image>
               --lib <lib path in the container> --design <results dir>
               --iterations N --period-ns 10 --label <text> --report <file>
"""
import argparse
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run_tests import make_image, tohost_address  # noqa: E402

GROUPS = ("Sequential", "Combinational", "Clock", "Macro", "Pad", "Total")


def parse_power(block: str):
    rows = {}
    for line in block.splitlines():
        parts = line.split()
        if parts and parts[0] in GROUPS and len(parts) >= 5:
            try:
                rows[parts[0]] = [float(x) for x in parts[1:5]]
            except ValueError:
                pass
    return rows


def section(text: str, name: str) -> str:
    m = re.search(rf"=== {name}\n(.*?)(?:\n=== |\Z)", text, re.S)
    return m.group(1) if m else ""


def hierarchize_saif(saif):
    """A netlist with a kept module (ORFS SYNTH_KEEP_MODULES) has a level of
    hierarchy, which the gate-level simulation flattens into names with a '/'
    (u_top.u_core/net6244, INSTANCE u_top.u_core/_23300_). OpenSTA rejects a
    '/' in a SAIF name and, once it is escaped, still cannot match the name
    to the net inside the hierarchical instance u_top.u_core. So rebuild the
    hierarchy: every entry whose name has a '/' moves into nested INSTANCE
    blocks named by the parts before the last '/'.

    Verilator writes one SAIF entry per line: "(INSTANCE name", "(NET", a
    net "(name (T0 ..) ..)" on one line, and ")" on its own line."""
    class Node:
        def __init__(self, name):
            self.name, self.nets, self.kids = name, [], {}

        def child(self, name):
            if name not in self.kids:
                self.kids[name] = Node(name)
            return self.kids[name]

    def split(name):             # a '/' (also an already escaped one) separates levels
        return re.split(r"\\?/", name)

    lines = open(saif).read().split("\n")
    head, i = [], 0
    while i < len(lines) and not lines[i].strip().startswith("(INSTANCE"):
        head.append(lines[i])
        i += 1
    root = Node(None)
    stack = [(root, 0)]          # (node, levels it added); levels > 1 for a/b names
    in_net = False
    for line in lines[i:]:
        t = line.strip()
        if t.startswith("(INSTANCE "):
            parts = split(t[len("(INSTANCE "):].strip())
            node = stack[-1][0]
            for p in parts:
                node = node.child(p)
            stack.append((node, len(parts)))
        elif t == "(NET":
            in_net = True
        elif t == ")":
            if in_net:
                in_net = False
            elif len(stack) > 1:
                stack.pop()
        elif t.startswith("(") and in_net:
            name, rest = t[1:].split(" ", 1)
            parts = split(name)
            node = stack[-1][0]
            for p in parts[:-1]:
                node = node.child(p)
            node.nets.append(f"({parts[-1]} {rest}")
        elif t:
            head.append(line)    # anything else (closing the SAIFILE) is kept as is

    out = [l for l in head if l.strip() != ")"]

    def emit(node, depth):
        ind = " " * depth
        out.append(f"{ind}(INSTANCE {node.name}")
        if node.nets:
            out.append(f"{ind} (NET")
            out.extend(f"{ind}  {n}" for n in node.nets)
            out.append(f"{ind} )")
        for k in node.kids.values():
            emit(k, depth + 1)
        out.append(f"{ind})")

    for k in root.kids.values():
        emit(k, 1)
    out.append(")")
    with open(saif, "w") as f:
        f.write("\n".join(out) + "\n")


def main() -> int:
    ap = argparse.ArgumentParser()
    for a in ("--sim", "--elf", "--work", "--pnr-dir", "--image", "--lib", "--design",
              "--label", "--report"):
        ap.add_argument(a, required=True)
    ap.add_argument("--iterations", type=int, required=True)
    ap.add_argument("--period-ns", type=float, required=True)
    ap.add_argument("--scope", default="tb_top/g_cached/dut")
    ap.add_argument("--max-cycles", type=int, default=50_000_000)
    ap.add_argument("--skip-sim", action="store_true",
                    help="reuse the SAIF and sim.log of an earlier run in --work")
    a = ap.parse_args()

    pnr = os.path.abspath(a.pnr_dir)
    work = os.path.abspath(a.work)
    if not work.startswith(pnr + os.sep):
        sys.exit("power_run.py: --work must be inside --pnr-dir (mounted in the container)")
    os.makedirs(work, exist_ok=True)
    saif = os.path.join(work, "coremark.saif")

    # 1. simulation
    if not a.skip_sim:
        hexf = make_image(a.elf, work)
        sim = subprocess.run([a.sim, f"+hex={hexf}", f"+tohost={tohost_address(a.elf)}",
                              f"+max_cycles={a.max_cycles}", f"+dump_window={saif}"],
                             capture_output=True, text=True)
        with open(os.path.join(work, "sim.log"), "w") as f:
            f.write(sim.stdout + sim.stderr)
        hierarchize_saif(saif)
    m = re.search(r"DUMP WINDOW cycles=(\d+)", open(os.path.join(work, "sim.log")).read())
    if not m or not os.path.exists(saif):
        sys.exit(f"power_run.py: no activity window recorded (see {work}/sim.log)")
    window = int(m.group(1))

    # 2. OpenROAD
    def cpath(p):  # host path -> container path
        return "/work" + os.path.abspath(p)[len(pnr):]

    tcl = os.path.join(work, "power.tcl")
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "power.tcl")) as src, \
            open(tcl, "w") as dst:
        dst.write(src.read())
    env = {"LIB": a.lib, "ODB": cpath(os.path.join(a.design, "6_final.odb")),
           "SDC": cpath(os.path.join(a.design, "6_final.sdc")),
           "SPEF": cpath(os.path.join(a.design, "6_final.spef")),
           "SAIF": cpath(saif), "SCOPE": a.scope}
    envargs = [x for k, v in env.items() for x in ("-e", f"{k}={v}")]
    cmd = ["sudo", "docker", "run", "--rm", "-u", f"{os.getuid()}:{os.getgid()}", "-e", "HOME=/tmp",
           *envargs, "-v", f"{pnr}:/work", a.image, "bash", "-c",
           f"source ./env.sh > /dev/null && openroad -no_init -exit {cpath(tcl)}"]
    sta = subprocess.run(cmd, capture_output=True, text=True)
    text = sta.stdout + sta.stderr
    with open(os.path.join(work, "openroad.log"), "w") as f:
        f.write(text)
    default = parse_power(section(text, "POWER default activity"))
    simulated = parse_power(section(text, "POWER simulated activity"))
    annotation = section(text, "ANNOTATION").strip()
    if "Total" not in default or "Total" not in simulated:
        sys.exit(f"power_run.py: no power report (see {work}/openroad.log)")

    # 3. report
    t_window = window * a.period_ns * 1e-9
    p_sim = simulated["Total"][3]
    energy_iter = p_sim * t_window / a.iterations
    lines = [f"Power on {a.label}, typical corner, clock period {a.period_ns} ns",
             f"  workload: CoreMark timed part, {a.iterations} iteration(s), {window} cycles",
             "  group           internal    switching   leakage     total (mW)"]
    for name, rows in (("default activity", default), ("CoreMark activity", simulated)):
        lines.append(f"  {name}:")
        for g in GROUPS:
            if g in rows:
                r = rows[g]
                lines.append(f"    {g:<13} " + " ".join(f"{v * 1e3:11.4f}" for v in r))
    lines += [f"  CoreMark activity: {p_sim * 1e3:.3f} mW, "
              f"{energy_iter * 1e6:.2f} uJ per CoreMark iteration, "
              f"{p_sim * a.period_ns * 1e-9 * 1e12:.2f} pJ per cycle"]
    if annotation:
        lines.append("  activity annotation:")
        lines += ["    " + l for l in annotation.splitlines()[:12]]
    report = "\n".join(lines) + "\n"
    print(report, end="")
    os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
    with open(a.report, "w") as f:
        f.write(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
