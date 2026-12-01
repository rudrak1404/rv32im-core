#!/usr/bin/env python3
"""Summarise a RISCOF run log into results/compliance_report.txt.

RISCOF prints one line per test ending in ": Passed" or ": Failed". This
script lists them by suite directory, counts them, and exits nonzero if any
test failed or no test ran at all.

Usage: riscof_summary.py <riscof.log> <report.txt>
"""
import collections
import re
import sys


def main() -> int:
    log, report = sys.argv[1], sys.argv[2]
    rows = []
    ansi = re.compile(r"\x1b\[[0-9;]*m")   # RISCOF colours its log lines
    for line in open(log, errors="replace"):
        line = ansi.sub("", line)
        m = re.search(r"(\S*riscv-test-suite/(\S+?\.S))\s*:.*:\s*(Passed|Failed)\s*$", line)
        if m:
            rows.append((m.group(2), m.group(3)))
    if not rows:
        print(f"no test results found in {log}; last lines:")
        print("".join(open(log, errors="replace").readlines()[-25:]))
        return 1

    by_dir = collections.OrderedDict()
    for name, status in rows:
        d = "/".join(name.split("/")[:2])
        by_dir.setdefault(d, [0, 0])
        by_dir[d][0 if status == "Passed" else 1] += 1

    lines = ["riscv-arch-test 3.10.0 through RISCOF, signatures compared with Spike", ""]
    lines.append(f"{'suite':<24} {'passed':>7} {'failed':>7}")
    for d, (p, f) in by_dir.items():
        lines.append(f"{d:<24} {p:>7} {f:>7}")
    failed = [n for n, s in rows if s != "Passed"]
    lines.append("")
    lines.append(f"{len(rows) - len(failed)} of {len(rows)} tests passed")
    if failed:
        lines.append("failed:")
        lines += [f"  {n}" for n in failed]
    lines.append("")
    lines += [f"{s:<7} {n}" for n, s in rows]
    text = "\n".join(lines)
    with open(report, "w", newline="\n") as f:
        f.write(text + "\n")
    print("\n".join(lines[:len(by_dir) + 6 + (len(failed) + 1 if failed else 0)]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
