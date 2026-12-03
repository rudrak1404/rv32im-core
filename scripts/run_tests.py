#!/usr/bin/env python3
"""Run RISC-V test programs (ELF files) on the simulated core.

For each ELF: make a flat binary and a $readmemh image, look up the tohost
symbol, run the simulator, and record PASS / FAIL / TIMEOUT with the cycle and
instruction counts. Prints a table, writes it to --report, and exits nonzero
if any test that is expected to pass did not.

Usage:
  run_tests.py --sim <Vtb_top> --work <dir> [--report <file>]
               [--skip <name>=<reason> ...] <elf> [<elf> ...]
"""
import argparse
import os
import re
import subprocess
import sys

OBJCOPY = "riscv64-unknown-elf-objcopy"
NM = "riscv64-unknown-elf-nm"
HERE = os.path.dirname(os.path.abspath(__file__))


def tohost_address(elf: str) -> str:
    out = subprocess.run([NM, elf], capture_output=True, text=True, check=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[2] == "tohost":
            return parts[0]
    raise RuntimeError(f"{elf}: no tohost symbol")


def make_image(elf: str, work: str) -> str:
    name = os.path.splitext(os.path.basename(elf))[0]
    binf = os.path.join(work, name + ".bin")
    hexf = os.path.join(work, name + ".hex")
    subprocess.run([OBJCOPY, "-O", "binary", elf, binf], check=True)
    subprocess.run([sys.executable, os.path.join(HERE, "elf2hex.py"), binf, hexf], check=True)
    return hexf


def run_one(sim: str, elf: str, work: str, max_cycles: int, trace: bool, simargs=(),
            timeout: int = 600):
    name = os.path.splitext(os.path.basename(elf))[0]
    hexf = make_image(elf, work)
    args = [sim, f"+hex={hexf}", f"+tohost={tohost_address(elf)}",
            f"+max_cycles={max_cycles}", *simargs]
    if trace:
        args.append(f"+trace={os.path.join(work, name + '.trace')}")
    proc = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    text = proc.stdout + proc.stderr
    with open(os.path.join(work, name + ".log"), "w") as f:
        f.write(text)
    m = re.search(r"PASS cycles=(\d+) instret=(\d+)", text)
    if m and proc.returncode == 0:
        return "PASS", int(m.group(1)), int(m.group(2)), ""
    m = re.search(r"FAIL code=(\d+)", text)
    if m:
        return "FAIL", 0, 0, f"test case {m.group(1)}"
    if "TIMEOUT" in text:
        return "TIMEOUT", 0, 0, ""
    return "ERROR", 0, 0, text.strip().splitlines()[-1] if text.strip() else f"exit {proc.returncode}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--report")
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("--trace", action="store_true")
    ap.add_argument("--simarg", action="append", default=[],
                    help="extra simulator argument, e.g. +axi_stall=30")
    ap.add_argument("--skip", action="append", default=[],
                    help="name=reason: run it, but do not count a failure")
    ap.add_argument("elfs", nargs="+")
    a = ap.parse_args()

    os.makedirs(a.work, exist_ok=True)
    skips = dict(s.split("=", 1) for s in a.skip)

    rows, bad = [], 0
    for elf in sorted(a.elfs):
        name = os.path.splitext(os.path.basename(elf))[0]
        status, cyc, inst, note = run_one(a.sim, elf, a.work, a.max_cycles, a.trace, a.simarg)
        if status != "PASS" and name in skips:
            status, note = "SKIP", skips[name]
        elif status != "PASS":
            bad += 1
        cpi = f"{cyc / inst:.3f}" if inst else "-"
        rows.append((name, status, cyc, inst, cpi, note))

    width = max(len(r[0]) for r in rows)
    lines = [f"{'test':<{width}}  {'result':<7} {'cycles':>9} {'instret':>9} {'cpi':>6}  note"]
    for name, status, cyc, inst, cpi, note in rows:
        lines.append(f"{name:<{width}}  {status:<7} {cyc:>9} {inst:>9} {cpi:>6}  {note}")
    passed = sum(1 for r in rows if r[1] == "PASS")
    skipped = sum(1 for r in rows if r[1] == "SKIP")
    lines.append(f"\n{passed} passed, {bad} failed, {skipped} skipped, {len(rows)} total")
    report = "\n".join(lines)
    print(report)
    if a.report:
        os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
        with open(a.report, "w", newline="\n") as f:
            f.write(report + "\n")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
