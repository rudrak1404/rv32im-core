#!/usr/bin/env python3
"""Summarise a riscv-formal run (the checks directory made by genchecks.py).

Every <check>.sby has a work directory <check>/ in which SymbiYosys writes
`status` ("PASS 0 14": result, return code, seconds). The report lists each
check with its result and run time, failures first with the assertion that
failed and the counterexample trace, then the cover points reached.

Exit status 0 only if every check that ran passed (checks left out with
make formal FORMAL_CHECKS=... are listed as NOT RUN).
"""
import glob
import os
import re
import sys


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: formal_summary.py <checks dir> <report>")
    checks_dir, report = sys.argv[1], sys.argv[2]

    rows = []
    for sby in sorted(glob.glob(os.path.join(checks_dir, "*.sby"))):
        name = os.path.splitext(os.path.basename(sby))[0]
        work = os.path.join(checks_dir, name)
        status_file = os.path.join(work, "status")
        result, secs, detail = "NOT RUN", "", ""
        # depth as checks.cfg gives it (SymbiYosys counts one more step); read
        # from the copy in the work directory, which is what actually ran
        cfg = os.path.join(work, "config.sby")
        m = re.search(r"^depth\s+(\d+)", open(cfg if os.path.exists(cfg) else sby).read(), re.M)
        depth = str(int(m.group(1)) - 1) if m else ""
        if os.path.exists(status_file):
            parts = open(status_file).read().split()
            result = parts[0] if parts else "UNKNOWN"
            secs = parts[2] if len(parts) > 2 else ""
        elif os.path.isdir(work):
            result = "UNFINISHED"
        log = os.path.join(work, "logfile.txt")
        if result not in ("PASS", "NOT RUN") and os.path.exists(log):
            text = open(log, errors="replace").read()
            m = re.search(r"Assert failed in \S+: (.*)", text)
            if m:
                detail = "assertion " + m.group(1).strip()
            m = re.search(r"counterexample trace: (\S+)", text)
            if m:
                detail += "; trace " + os.path.join(work, m.group(1).split(name + "/", 1)[-1])
            if not detail:
                lines = [l for l in text.splitlines() if "ERROR" in l or "error" in l]
                detail = lines[-1].strip() if lines else ""
        rows.append((name, result, depth, secs, detail))

    covers = []
    cover_log = os.path.join(checks_dir, "cover", "logfile.txt")
    if os.path.exists(cover_log):
        for m in re.finditer(r"Reached cover statement in step (\d+) at \S+ (cover_stmts\.vh:\d+)",
                             open(cover_log, errors="replace").read()):
            covers.append((m.group(2), int(m.group(1))))

    passed = sum(1 for r in rows if r[1] == "PASS")
    not_run = sum(1 for r in rows if r[1] == "NOT RUN")
    bad = len(rows) - passed - not_run
    order = {"FAIL": 0, "ERROR": 1, "UNFINISHED": 2, "UNKNOWN": 3, "NOT RUN": 4, "PASS": 5}
    rows.sort(key=lambda r: (order.get(r[1], 3), r[0]))
    total_secs = sum(int(r[3]) for r in rows if r[3].isdigit())
    slowest = max((r for r in rows if r[3].isdigit()), key=lambda r: int(r[3]), default=None)

    out = []
    out.append(f"riscv-formal: {passed} of {len(rows) - not_run} checks run pass"
               + (f" ({not_run} not run)" if not_run else ""))
    out.append(f"solver time {total_secs // 3600} h {total_secs % 3600 // 60} min in total"
               + (f"; slowest {slowest[0]} ({int(slowest[3]) // 60} min)" if slowest else ""))
    out.append("")
    out.append(f"{'check':<24} {'result':<11} {'depth':>5} {'seconds':>8}  detail")
    for name, result, depth, secs, detail in rows:
        out.append(f"{name:<24} {result:<11} {depth:>5} {secs:>8}  {detail}")
    if covers:
        out.append("")
        out.append("cover points reached (step = cycles after reset):")
        for where, step in sorted(covers):
            out.append(f"  {where:<20} step {step}")
    text = "\n".join(out) + "\n"

    os.makedirs(os.path.dirname(os.path.abspath(report)), exist_ok=True)
    with open(report, "w") as f:
        f.write(text)
    print(text, end="")
    sys.exit(0 if passed and not bad else 1)


if __name__ == "__main__":
    main()
