#!/usr/bin/env python3
"""Print the headline numbers from the reports in results/.

make all ends with this. The first block is what make all has just run; the
second is read from the reports the other targets wrote (in a fresh clone,
the ones committed with the repository), with the command that reruns each.
"""
import argparse
import os
import re


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def last_line(text, pattern=None):
    lines = [l.strip() for l in text.splitlines() if l.strip()]
    if pattern:
        lines = [l for l in lines if re.search(pattern, l)]
    return lines[-1] if lines else "?"


def first_line(text, pattern):
    for l in text.splitlines():
        if re.search(pattern, l):
            return l.strip()
    return "?"


def coremark(text):
    head = text.splitlines()[0]
    m = re.search(r"CoreMark/MHz ([\d.]+)", text)
    t = re.search(r"ticks \(cycles in the timed part\) (\d+)", text)
    res = "PASS" if head.rstrip().endswith("PASS") else "FAIL"
    cfg = head.split(":")[0].replace("CoreMark on ", "")
    return f"{res}, {m.group(1) if m else '?'} CoreMark/MHz ({cfg}; {t.group(1) if t else '?'} timed cycles; not a certified score)"


def passed_lines(text):
    n = sum(1 for l in text.splitlines() if l.startswith("Passed"))
    f = sum(1 for l in text.splitlines() if l.startswith("Failed"))
    return f"{n} passed, {f} failed"


def power(text):
    m = re.search(r"CoreMark activity: ([\d.]+) mW, ([\d.]+) uJ", text)
    return f"{m.group(1)} mW running CoreMark, {m.group(2)} uJ per iteration" if m else "?"


def pnr(text):
    lines = text.splitlines()
    return f"{lines[0].strip()}; {lines[1].strip()}" if len(lines) > 1 else "?"


JUST_RUN = [
    ("riscv-tests", "isa_report.txt", lambda t: last_line(t)),
    ("directed tests", "directed_report.txt", lambda t: last_line(t)),
    ("core-specific tests", "hw_report.txt", lambda t: last_line(t)),
    ("CoreMark", "coremark_report.txt", coremark),
]

OTHERS = [
    ("negative controls", "negative_controls.txt", lambda t: last_line(t), "make negctl"),
    ("lockstep with Spike", "lockstep_tests.txt", lambda t: last_line(t), "make lockstep"),
    ("random programs vs Spike", "random_report.txt", lambda t: last_line(t), "make random"),
    ("riscv-arch-test", "compliance_report.txt", passed_lines, "make compliance"),
    ("UVM testbench", "uvm_report.txt", lambda t: last_line(t, "programs pass"), "make uvm"),
    ("functional coverage", "uvm_report.txt", lambda t: last_line(t, "functional coverage"), "make uvm"),
    ("riscv-formal", "formal_report.txt", lambda t: first_line(t, "^riscv-formal"), "make formal"),
    ("memory-system proofs", "sva_report.txt", lambda t: first_line(t, "^sva"), "make sva"),
    ("equivalence miters", "equiv_report.txt", lambda t: last_line(t, "miters pass"), "make equiv"),
    ("mutation campaign", "mutation_report.txt", lambda t: last_line(t, "mutants killed"), "make mutation"),
    ("sky130hd layout", "pnr_sky130hd.txt", pnr, "make pnr"),
    ("gate-level tests", "gl_report.txt", lambda t: last_line(t), "make gl"),
    ("gate-level riscv-arch-test", "gl_compliance_report.txt", passed_lines, "make gl-compliance"),
    ("gate-level CoreMark", "gl_coremark_report.txt", coremark, "make gl-coremark"),
    ("power, baseline layout", "power_baseline.txt", power, "make gl-power POWER_TAG=baseline"),
    ("low-power layout", "pnr_sky130hd_lp3.txt", pnr,
     "make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp3"),
    ("power, low-power layout", "power_lp3.txt", power, "make gl-power PNR_VARIANT=lp3 POWER_TAG=lp3"),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--results", default="results")
    args = ap.parse_args()

    print("\n=== make all: headline numbers (results/) ===")
    for name, f, fn in JUST_RUN:
        t = read(os.path.join(args.results, f))
        print(f"  {name:<28} {fn(t) if t else 'no report'}")

    print("\n=== other targets: their last reports in results/ (command to rerun) ===")
    for name, f, fn, cmd in OTHERS:
        p = os.path.join(args.results, f)
        t = read(p)
        if t is None:
            print(f"  {name:<28} no report ({cmd})")
            continue
        print(f"  {name:<28} {fn(t)}")
        print(f"  {'':<28} [{cmd}]")


if __name__ == "__main__":
    main()
