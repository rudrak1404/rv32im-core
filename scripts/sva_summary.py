#!/usr/bin/env python3
"""Summarise make sva: one line per SymbiYosys task (<job>_<task>/status).

Exit status 0 only if every task that ran passed (SVA_TASKS can leave some out).
"""
import glob
import os
import re
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: sva_summary.py <sva dir> <report>")
    sva_dir, report = sys.argv[1], sys.argv[2]

    rows = []
    for sby in sorted(glob.glob(os.path.join(sva_dir, "*.sby"))):
        job = os.path.splitext(os.path.basename(sby))[0]
        text = open(sby).read()
        m = re.search(r"\[tasks\]\n(.*?)\n\n", text, re.S)
        tasks = m.group(1).split() if m else [""]
        for task in tasks:
            name = f"{job}_{task}" if task else job
            status = os.path.join(sva_dir, name, "status")
            result, secs, detail = "NOT RUN", "", ""
            if os.path.exists(status):
                parts = open(status).read().split()
                result = parts[0] if parts else "UNKNOWN"
                secs = parts[2] if len(parts) > 2 else ""
            log = os.path.join(sva_dir, name, "logfile.txt")
            if os.path.exists(log):
                log_text = open(log, errors="replace").read()
                if result == "PASS" and task == "cover":
                    steps = [int(s) for s in re.findall(r"Reached cover statement in step (\d+)", log_text)]
                    if steps:
                        detail = f"{len(steps)} cover points reached, deepest at step {max(steps)}"
                elif result != "PASS":
                    hits = re.findall(r"(Assert failed in .*|ERROR.*|Unreached cover statement.*)", log_text)
                    detail = hits[0].strip() if hits else ""
            rows.append((name, result, secs, detail))

    passed = sum(1 for r in rows if r[1] == "PASS")
    not_run = sum(1 for r in rows if r[1] == "NOT RUN")
    bad = len(rows) - passed - not_run
    out = [f"sva: {passed} of {len(rows) - not_run} proof tasks run pass"
           + (f" ({not_run} not run)" if not_run else ""), "",
           f"{'task':<24} {'result':<8} {'seconds':>8}  detail"]
    out += [f"{n:<24} {r:<8} {s:>8}  {d}" for n, r, s, d in rows]
    text = "\n".join(out) + "\n"
    os.makedirs(os.path.dirname(os.path.abspath(report)), exist_ok=True)
    with open(report, "w") as f:
        f.write(text)
    print(text, end="")
    sys.exit(0 if passed and not bad else 1)


if __name__ == "__main__":
    main()
