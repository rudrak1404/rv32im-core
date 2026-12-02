#!/usr/bin/env python3
"""Generate riscv-dv programs for this core with pygen and assemble them.

  riscvdv_gen.py --out DIR [--tests T ...] [--iterations N] [--start-seed S]
                 [--jobs J]

For every test in verif/riscv-dv/rv32im/testlist.yaml (or --tests) and
every seed, runs riscv-dv's Python generator with this core's setting
(verif/riscv-dv/rv32im/riscv_core_setting.py) and assembles the program
with riscv-dv's linker script, the same gcc command as riscv-dv's run.py.
Prints the paths of the valid programs, one per line (also written to
DIR/programs.txt), and writes every rejected one with its reason to
DIR/rejected.txt.

A program is rejected when pygen fails, when it does not assemble, when it
does not pass on Spike, or when Spike takes an access fault in it. The last
two come from pygen bugs in this riscv-dv commit: its load/store streams no
longer keep the base register away from x0 and from registers that other
instructions overwrite (the constraint is commented out, "TODO Getting
pyvsc error"), so some programs use `la zero` (does not assemble) or load
through a clobbered register outside memory. Such a program is not valid on
this platform (the core ignores bus errors, docs/spec.md; Spike faults), so
it would only measure the generator.

pygen is called directly rather than through run.py: run.py's pyflow step
starts pygen with Python's default multiprocessing method, which on Python
3.14 is forkserver, and pygen's scripts (no __main__ guard) only work with
fork. The launcher below selects fork, runs the script, and leaves with
os._exit: after generating, pygen's interpreter otherwise never finishes
shutting down (a thread left behind), and when a generator worker dies the
multiprocessing pool waits forever, hence also the timeout.

Run it with the Python of ~/riscv-tools/verif-venv (pyvsc and friends).
"""
import argparse
import concurrent.futures as cf
import os
import shutil
import subprocess
import sys

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import lockstep  # noqa: E402  (Spike and its settings)
TARGET = os.path.join(ROOT, "verif", "riscv-dv", "rv32im")
DV = os.path.expanduser(os.environ.get("RISCV_DV", "~/riscv-tools/riscv-dv"))
ISA = "rv32im_zicsr_zifencei"
CC = ["riscv64-unknown-elf-gcc", f"-march={ISA}", "-mabi=ilp32", "-static", "-mcmodel=medany",
      "-fvisibility=hidden", "-nostdlib", "-nostartfiles", f"-I{DV}/user_extension",
      f"-T{DV}/scripts/link.ld"]
LAUNCH = """
import multiprocessing, os, runpy, sys, traceback

class InlinePool:
    # pygen generates its one test in a multiprocessing pool; run it in this
    # process instead, so that a failure is an exit code, not a hung pool
    def __init__(self, *args, **kwargs):
        pass
    def __enter__(self):
        return self
    def __exit__(self, *exc):
        return False
    def map(self, fn, items):
        return [fn(x) for x in items]

multiprocessing.Pool = InlinePool
sys.argv = sys.argv[1:]
code = 0
try:
    runpy.run_path(sys.argv[0], run_name='__main__')
except BaseException:
    traceback.print_exc()
    code = 1
sys.stdout.flush()
sys.stderr.flush()
os._exit(code)
"""
GEN_TIMEOUT = 900


def install_target():
    dst = os.path.join(DV, "pygen", "pygen_src", "target", "rv32im")
    os.makedirs(dst, exist_ok=True)
    shutil.copy(os.path.join(TARGET, "riscv_core_setting.py"), dst)


def gen_one(test, seed, out):
    name = f"{test['test']}_{seed}"
    stem = os.path.join(out, "asm", name)
    opts = ["--" + o[1:] for o in test.get("gen_opts", "").split() if o.startswith("+")]
    cmd = [sys.executable, "-c", LAUNCH,
           os.path.join(DV, "pygen", "pygen_src", "test", test["gen_test"] + ".py"),
           "--num_of_tests=1", "--start_idx=0", f"--asm_file_name={stem}",
           f"--log_file_name={stem}.log", "--target=rv32im", f"--gen_test={test['gen_test']}",
           f"--seed={seed}", "--disable_compressed_instr=1"] + opts
    env = dict(os.environ, PYTHONPATH=os.path.join(DV, "pygen"))
    try:
        r = subprocess.run(cmd, cwd=DV, env=env, capture_output=True, text=True,
                           timeout=GEN_TIMEOUT)
    except subprocess.TimeoutExpired:
        return name, None, f"pygen did not finish in {GEN_TIMEOUT} s"
    asm = stem + "_0.S"
    if r.returncode != 0 or not os.path.exists(asm):
        last = [l for l in r.stderr.splitlines() if l.strip()][-1:] or ["?"]
        return name, None, f"pygen failed: {last[0].strip()[:150]}"
    elf = os.path.join(out, name + ".elf")
    r = subprocess.run(CC + [asm, "-o", elf], capture_output=True, text=True)
    if r.returncode != 0:
        err = next((l for l in r.stderr.splitlines() if "Error" in l), r.stderr[-150:])
        return name, None, f"does not assemble: {err.split('Error: ', 1)[-1][:120]}"
    log = stem + ".spike"
    try:
        s = subprocess.run([lockstep.SPIKE] + lockstep.SPIKE_FLAGS + [f"--log={log}", elf],
                           capture_output=True, text=True, timeout=600)
    except subprocess.TimeoutExpired:
        return name, None, "Spike did not finish"
    if s.returncode != 0:
        return name, None, f"fails on Spike (exit {s.returncode})"
    fault = access_fault(log)
    if fault:
        return name, None, fault
    return name, elf, ""


def access_fault(log):
    """The first access fault Spike took, seen as the trap handler reading
    mcause = 1, 5 or 7 (instruction, load, store access fault)."""
    names = {1: "instruction", 5: "load", 7: "store"}
    for line in open(log, errors="replace"):
        parts = line.split()
        # core   0: 3 0x<pc> (0x<insn>) x<rd> 0x<value> ...
        if len(parts) < 7 or not parts[4].startswith("(0x"):
            continue
        insn = int(parts[4][1:-1], 16)
        if (insn & 0x7F) == 0x73 and (insn >> 12) & 7 and (insn >> 20) == 0x342:
            value = int(parts[6], 16)
            if value in names:
                return f"{names[value]} access fault on Spike (outside the memory map)"
    return ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--tests", nargs="*", default=[])
    ap.add_argument("--iterations", type=int, default=1)
    ap.add_argument("--start-seed", type=int, default=1)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    a = ap.parse_args()
    os.makedirs(os.path.join(a.out, "asm"), exist_ok=True)
    install_target()
    tests = yaml.safe_load(open(os.path.join(TARGET, "testlist.yaml")))
    if a.tests:
        unknown = set(a.tests) - {t["test"] for t in tests}
        if unknown:
            sys.exit(f"not in testlist.yaml: {', '.join(sorted(unknown))}")
        tests = [t for t in tests if t["test"] in a.tests]
    jobs = [(t, s) for t in tests for s in range(a.start_seed, a.start_seed + a.iterations)]
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        done = list(ex.map(lambda j: gen_one(j[0], j[1], a.out), jobs))
    rejected = [(n, why) for n, elf, why in done if not elf]
    with open(os.path.join(a.out, "rejected.txt"), "w") as f:
        f.write(f"{len(rejected)} of {len(done)} generated programs rejected\n")
        for n, why in rejected:
            f.write(f"{n:<40} {why}\n")
    valid = [elf for _, elf, _ in done if elf]
    with open(os.path.join(a.out, "programs.txt"), "w") as f:
        f.write("".join(e + "\n" for e in valid))
    print(f"riscv-dv: {len(valid)} of {len(done)} programs valid "
          f"(rejected: {os.path.join(a.out, 'rejected.txt')})", file=sys.stderr)
    print("\n".join(valid))


if __name__ == "__main__":
    main()
