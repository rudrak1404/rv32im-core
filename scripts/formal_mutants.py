#!/usr/bin/env python3
"""Negative controls for the proofs: does formal catch the planted bugs?

Takes the hand-made mutants of scripts/negative_controls.py, applies each to
a copy of the RTL, and runs the proofs that cover the mutated block:

  core (rtl/core)     riscv-formal (make formal), a subset of the checks
  caches, AXI master  make sva (the safety and bounded tasks)

A mutant is killed when a check fails. Checks stop after --timeout seconds;
a mutant whose checks all pass or time out survives. Survivors are expected
where the proof leaves the bug out on purpose: ALTOPS replaces the divider's
arithmetic, and no check covers CSR values (the RVFI port has no CSR
signals yet).

Checks run at depth 15 (--depth) with a 900 s cap each (--timeout); a core
mutant stops at its first failing check.

Usage: formal_mutants.py --work <dir> --report <file> [--only name ...]
"""
import argparse
import glob
import os
import re
import shutil
import signal
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from negative_controls import MUTANTS  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# The riscv-formal checks run for a core mutant: the consistency and bus checks and
# one instruction of each kind.
CORE_CHECKS = ("reg_ch0 pc_fwd_ch0 pc_bwd_ch0 causal_ch0 unique_ch0 ill_ch0 "
               "insn_add_ch0 insn_addi_ch0 insn_lw_ch0 insn_sw_ch0 insn_beq_ch0 "
               "insn_jal_ch0 insn_jalr_ch0 insn_mul_ch0 insn_div_ch0 bus_imem_ch0 bus_dmem_ch0")

SVA_FOR = {"rv_dcache.sv": "dcache", "rv_icache.sv": "icache", "rv_axi_master.sv": "axi_master"}


def run(cmd, log, watch_dir=None):
    """Run make; with watch_dir, stop as soon as any check there has FAILed
    (the mutant is killed, the remaining checks would only cost time)."""
    with open(log, "w") as f:
        proc = subprocess.Popen(cmd, cwd=ROOT, stdout=f, stderr=subprocess.STDOUT,
                                start_new_session=True)
        while True:
            try:
                return proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass
            if watch_dir and any(open(s).read().startswith("FAIL")
                                 for s in glob.glob(os.path.join(watch_dir, "*", "status"))):
                os.killpg(proc.pid, signal.SIGTERM)
                proc.wait()
                # let make's summary step run on what finished
                subprocess.run(["python3", "scripts/formal_summary.py", watch_dir,
                                os.path.join(os.path.dirname(log), "formal_report.txt")],
                               cwd=ROOT, stdout=f, stderr=subprocess.STDOUT)
                return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--timeout", type=int, default=900)
    ap.add_argument("--jobs", type=int, default=10)
    ap.add_argument("--only", nargs="*", default=[])
    ap.add_argument("--depth", type=int, default=15,
                    help="cap every riscv-formal depth at this many cycles")
    args = ap.parse_args()

    # riscv-formal configuration with the depths capped: a planted bug shows
    # within a few cycles, and shallower checks finish much sooner.
    os.makedirs(args.work, exist_ok=True)
    cfg = os.path.abspath(os.path.join(args.work, "checks.cfg"))
    out, section = [], None
    for line in open(os.path.join(ROOT, "verif", "formal", "checks.cfg")):
        if line.startswith("["):
            section = line.strip()
        elif section == "[depth]" and line.split() and not line.startswith("#"):
            parts = line.split()
            line = " ".join([parts[0]] + [str(min(int(n), args.depth)) for n in parts[1:]]) + "\n"
        out.append(line)
    open(cfg, "w").write("".join(out))

    rows = []
    for name, rel, old, new in MUTANTS:
        if args.only and name not in args.only:
            continue
        work = os.path.join(args.work, name)
        shutil.rmtree(work, ignore_errors=True)
        rtl = os.path.join(work, "rtl")
        shutil.copytree(os.path.join(ROOT, "rtl"), rtl)
        path = os.path.normpath(os.path.join(rtl, "core", rel))
        text = open(path).read()
        if text.count(old) != 1:
            rows.append((name, "ERROR", "mutation text not found exactly once"))
            continue
        open(path, "w").write(text.replace(old, new))
        base = os.path.basename(path)

        if "/mem/" not in path.replace("\\", "/"):
            report = os.path.join(work, "formal_report.txt")
            run(["make", "formal", f"FORMAL_RTL={rtl}", f"BUILD={work}/build",
                 f"RESULTS={work}", f"FORMAL_JOBS={args.jobs}",
                 f"FORMAL_TIMEOUT={args.timeout}", f"FORMAL_CHECKS={CORE_CHECKS}",
                 f"FORMAL_CFG={cfg}"],
                os.path.join(work, "make.log"),
                watch_dir=os.path.join(work, "build", "formal", "cores", "rv32im", "checks"))
        elif base in SVA_FOR:
            report = os.path.join(work, "sva_report.txt")
            run(["make", "sva", f"FORMAL_RTL={rtl}", f"BUILD={work}/build",
                 f"RESULTS={work}", f"SVA_JOBS={SVA_FOR[base]}", "SVA_TASKS=safety bounded"],
                os.path.join(work, "make.log"))
        else:
            rows.append((name, "NO PROOF", f"no proof covers {base} yet"))
            continue

        text = open(report).read() if os.path.exists(report) else ""
        failed = re.findall(r"^(\S+)\s+FAIL\b", text, re.M)
        timed_out = re.findall(r"^(\S+)\s+TIMEOUT\b", text, re.M)
        if failed:
            rows.append((name, "KILLED", "failing: " + " ".join(failed)))
        elif not text:
            rows.append((name, "ERROR", "no report, see " + os.path.join(work, "make.log")))
        else:
            rows.append((name, "SURVIVED",
                         ("timed out: " + " ".join(timed_out)) if timed_out else "all checks pass"))
        print(f"{name:<34} {rows[-1][1]:<9} {rows[-1][2]}", flush=True)

    killed = sum(1 for r in rows if r[1] == "KILLED")
    proved = sum(1 for r in rows if r[1] in ("KILLED", "SURVIVED"))
    out = [f"formal negative controls: {killed} of {proved} mutants with a proof killed "
           f"({len(rows) - proved} without a proof)", ""]
    out += [f"{n:<34} {s:<9} {d}" for n, s, d in rows]
    os.makedirs(os.path.dirname(os.path.abspath(args.report)), exist_ok=True)
    open(args.report, "w").write("\n".join(out) + "\n")
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
