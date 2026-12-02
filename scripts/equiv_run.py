#!/usr/bin/env python3
"""Run the equivalence miters (verif/equiv): this core against ultraembedded.

For each template of verif/equiv/gen_miters.py, two jobs:
  <name>       the miter: both cores store the same value      expected PASS
  <name>:NEG   negative control: the values differ by one         expected FAIL
A job meets its expectation or the run fails. The engine is ABC's bmc3 on an
AIGER export, with the yosys pass list of riscv-equivalence-checking's
formal/run_abc.sh (single clock edge, async2sync/dffunmap: one BMC frame per
cycle). The proof is bounded: every value of the symbolic inputs, within the
template's cycle budget.

Usage: equiv_run.py --work DIR --report FILE [--jobs J] [--timeout S] [--only NAME ...]
"""
import argparse
import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ADIR = os.path.join(ROOT, "third_party", "ultraembedded_riscv", "core", "riscv")


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def job(work, name, depth, neg, timeout):
    tag = name + ("_NEG" if neg else "")
    aig = os.path.join(work, tag + ".aig")
    adir = os.path.join(work, "ultra")       # copied there: the repository path may hold spaces
    a_src = " ".join(sorted(os.path.join(adir, f) for f in os.listdir(adir) if f.endswith(".v")))
    script = (f"read_verilog -formal {'-DNEG ' if neg else ''}-I {adir} {a_src} "
              f"{os.path.join(work, 'core_c.v')} {os.path.join(work, f'miter_{name}.v')}; "
              f"prep -top miter_{name}; flatten; async2sync; dffunmap; chformal -assume -early; "
              "memory_map; opt -fast; setundef -undriven -anyseq; opt_clean; techmap; opt -fast; "
              f"dffunmap; abc -g AND -fast; opt_clean; write_aiger -I -B -zinit "
              f"-map {aig[:-4]}.aim {aig}")
    t0 = time.time()
    y = run(["yosys", "-q", "-p", script])
    if y.returncode != 0 or not os.path.exists(aig):
        err = next((l for l in (y.stdout + y.stderr).splitlines() if "ERROR" in l), y.stderr[-200:])
        return tag, "ERROR", 0, err.strip()
    try:
        a = run(["yosys-abc", "-c", f"read_aiger {aig}; fold; strash; bmc3 -F {depth} -v; "
                 f"write_cex -a {aig[:-4]}.cex"], timeout=timeout)
        out = a.stdout + a.stderr
    except subprocess.TimeoutExpired:
        return tag, "TIMEOUT", time.time() - t0, f"no answer in {timeout} s"
    secs = time.time() - t0
    m = re.search(r"Output \d+ of miter .* was asserted in frame (\d+)", out)
    if m:
        return tag, "FAIL", secs, f"assertion fails in frame {m.group(1)} ({aig[:-4]}.cex)"
    if re.search(r"No output asserted in \d+ frames", out):
        return tag, "PASS", secs, f"{depth} frames"
    return tag, "UNKNOWN", secs, out.strip().splitlines()[-1][:120] if out.strip() else ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--timeout", type=int, default=3600)
    ap.add_argument("--only", nargs="*", default=[])
    ap.add_argument("--rtl", default=os.path.join(ROOT, "rtl"),
                    help="rtl/ tree of this core to use (a mutated copy for negative checks)")
    a = ap.parse_args()
    work = os.path.abspath(a.work)
    os.makedirs(work, exist_ok=True)
    if not os.path.isdir(ADIR):
        sys.exit("ultraembedded riscv not found: run scripts/fetch_deps.sh")

    core = [os.path.join(os.path.abspath(a.rtl), f.split("/", 1)[1])
            for f in open(os.path.join(ROOT, "rtl", "core", "files.f")).read().split()
            if f.startswith("rtl/core/")]
    sv = run(["sv2v", "-DSYNTHESIS", *core])
    if sv.returncode != 0:
        sys.exit("sv2v failed:\n" + sv.stderr[-2000:])
    open(os.path.join(work, "core_c.v"), "w").write(sv.stdout)
    os.makedirs(os.path.join(work, "ultra"), exist_ok=True)
    for f in os.listdir(ADIR):
        if f.endswith(".v"):
            shutil.copy(os.path.join(ADIR, f), os.path.join(work, "ultra", f))
    gen = run([sys.executable, os.path.join(ROOT, "verif", "equiv", "gen_miters.py"), work], check=True)
    depths = {l.split()[0]: int(l.split()[1]) for l in gen.stdout.splitlines()}
    names = [n for n in depths if not a.only or n in a.only]

    jobs = [(n, neg) for n in names for neg in (False, True)]
    results = {}
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        futs = {ex.submit(job, work, n, depths[n], neg, a.timeout): (n, neg) for n, neg in jobs}
        for f in cf.as_completed(futs):
            n, neg = futs[f]
            tag, status, secs, detail = f.result()
            results[(n, neg)] = (status, secs, detail)
            print(f"{tag:<16} {status:<8} {secs:7.0f} s  {detail}", flush=True)

    rows = [f"{'miter':<16} {'expected':<9} {'result':<8} {'seconds':>8}  detail"]
    bad = 0
    for n in names:
        for neg in (False, True):
            status, secs, detail = results[(n, neg)]
            want = "FAIL" if neg else "PASS"
            ok = status == want
            bad += not ok
            rows.append(f"{n + (':NEG' if neg else ''):<16} {want:<9} {status:<8} {secs:8.0f}  "
                        f"{'' if ok else 'UNEXPECTED: '}{detail}")
    summary = (f"{sum(1 for n in names if results[(n, False)][0] == 'PASS')} of {len(names)} miters pass "
               f"(this core and ultraembedded store the same value for every symbolic input), "
               f"{sum(1 for n in names if results[(n, True)][0] == 'FAIL')} of {len(names)} negative "
               f"controls fail as they must; {bad} unexpected")
    with open(a.report, "w", newline="\n") as f:
        f.write("\n".join(rows + ["", summary]) + "\n")
    print(summary)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
