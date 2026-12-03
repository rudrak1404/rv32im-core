#!/usr/bin/env python3
"""Mutation campaign: how many single-operator bugs does the verification flow catch?

Each mutant changes one operator or constant on one line of the RTL (a copy;
the sources are never touched), with the classic mutation operators (the same
set as the mutation analysis in riscv-equivalence-checking, harness/mutate_A.py):

  AOR  ' + ' <-> ' - '        ROR  '==' <-> '!='        LCR  '&&' <-> '||'
  BOR  ' & ' <-> ' | '        UOI  drop a leading '!' or '~'
  CST  1'b0 <-> 1'b1

Sites inside formal-only code (the `ifdef branches for RISCV_FORMAL_ALTOPS,
RV_FORMAL_FREE_PRED, RV_DCACHE_FORMAL, RV_ICACHE_FORMAL) are skipped: they
are not part of the simulated design. A fixed-seed sample of the remaining
sites is run, plus m000, an unmutated copy that must pass (sanity).

Detection flow for each mutant, in order, stopping at the first failure:
  1. self-checking tests: directed, hw and riscv-tests (tests that fail by
     design are left out), system configuration (caches, predictor)
  2. the unit testbench of the mutated block, if it has one (tb/unit)
  3. lockstep with Spike: random programs (scripts/gen_random.py) with the
     AXI slave stalling 30 % of the time, compared per instruction
A mutant that does not build is INVALID (not counted). Survivors are listed
with their source line for classification (docs/verification_plan.md).

Usage: mutation_campaign.py --build DIR --report FILE [--count N] [--jobs J]
                            [--random R] [--only 3 17 ...]
"""
import argparse
import concurrent.futures as cf
import glob
import json
import os
import random
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import lockstep  # noqa: E402

SEED = 2026
OPS = [  # (name, regex for the original text, replacement)
    ("AOR+-", r" \+ ", " - "), ("AOR-+", r" - ", " + "),
    ("ROR==", r"==", "!="), ("ROR!=", r"!=", "=="),
    ("LCR&&", r"&&", "||"), ("LCR||", r"\|\|", "&&"),
    ("BOR&|", r"(?<![&|]) & (?![&|=])", " | "), ("BOR|&", r"(?<![&|]) \| (?![&|=])", " & "),
    ("UOI!", r"!(?=[A-Za-z_(])", ""), ("UOI~", r"~(?=[A-Za-z_(])", ""),
    ("CST01", r"1'b0", "1'b1"), ("CST10", r"1'b1", "1'b0"),
]
# declarations, ports, parameters, preprocessor lines: no behaviour to mutate
SKIP = re.compile(r"^\s*(`|input\b|output\b|parameter\b|localparam\b|module\b|import\b|typedef\b|"
                  r"package\b|(logic|wire|bit|int)\b[^=]*;\s*$)")
FORMAL_ONLY = {"RISCV_FORMAL_ALTOPS", "RV_FORMAL_FREE_PRED", "RV_DCACHE_FORMAL", "RV_ICACHE_FORMAL"}
BY_DESIGN = {"rv32ui-p-ma_data", "rv32mi-p-pmpaddr", "rv32mi-p-breakpoint"}
# Survivors analysed by hand (docs/verification_plan.md, Layer 8), keyed by
# (file, line, column, operator) of this RTL, so the report says why each one
# is harmless. Any change to the RTL turns a stale key into "not analysed",
# which is the point: a survivor without a note is a gap to look at.
EQUIV = "equivalent"
PERF = "performance only"
SURVIVOR_NOTES = {
    ("rv_axi_master.sv", 76, 18, "CST01"):
        f"{EQUIV}: reset value of w_pend; W_IDLE sets it before W_SEND reads it",
    ("rv_core.sv", 482, 22, "CST01"):
        f"{EQUIV}: reset value of m_mispredict, read only with m_valid",
    ("rv_core.sv", 249, 20, "CST01"):
        f"{EQUIV}: reset value of e_exc_in, read only with e_valid",
    ("rv_core.sv", 609, 21, "CST01"):
        f"{EQUIV}: reset value of w_trap, read only with w_valid",
    ("rv_core.sv", 496, 20, "CST01"):
        f"{EQUIV}: reset value of m_exc_in, read only with m_valid",
    ("rv_core.sv", 439, 30, "LCR&&"):
        f"{PERF}: the divider is acknowledged during a freeze (it ignores the "
        "acknowledge while busy); it returns to idle, the divide still in EX starts "
        "again and computes the same result",
    ("rv_bpred.sv", 84, 25, "ROR=="):
        f"{PERF}: BHT counter update; EX checks every prediction",
    ("rv_bpred.sv", 57, 39, "LCR&&"):
        f"{PERF}: a BTB lookup that ignores the valid bit or the tag predicts from a "
        "wrong entry; EX checks every prediction",
    ("rv_icache.sv", 93, 16, "LCR&&"):
        f"{EQUIV}: the fill buffer is also written in cycles without an acknowledge, "
        "but the last write to each word before fill_word moves on is the acknowledged "
        "one",
    ("rv_decoder.sv", 195, 48, "LCR||"):
        f"{EQUIV}: ctrl.csr_rd is never read (dead field)",
    ("rv_axi_master.sv", 136, 25, "ROR=="):
        f"{EQUIV}: read data taken on RVALID and RREADY raised a cycle later; the slave "
        "holds RVALID and RDATA until RREADY (AXI rule), so only the timing changes",
    ("rv_csr.sv", 171, 22, "CST01"):
        "not observable: reset value of MIE; every program enters through MRET, which "
        "loads MIE from MPIE (0), and the core takes no interrupts",
    ("rv_bpred.sv", 85, 31, "AOR-+"):
        f"{PERF}: BHT counter update; EX checks every prediction",
    ("rv_bpred.sv", 85, 14, "ROR=="):
        f"{PERF}: BHT counter update; EX checks every prediction",
    ("rv_bpred.sv", 69, 29, "LCR&&"):
        f"{PERF}: prediction without a BTB hit; EX checks every prediction",
    ("rv_core.sv", 394, 27, "LCR&&"):
        f"{PERF}: e_fire only drives the predictor update",
}


def note_for(site):
    return SURVIVOR_NOTES.get((site["file"].split("/")[-1], site["line"], site["col"], site["op"]))

# blocks with their own unit testbench (tb/unit, make unit)
UNIT_TB = {"rv_decoder.sv": "tb_decoder", "rv_alu.sv": "tb_alu", "rv_branch.sv": "tb_alu",
           "rv_mul.sv": "tb_muldiv", "rv_div.sv": "tb_muldiv", "rv_regfile.sv": "tb_regfile"}


def code_part(line):
    i = line.find("//")
    return line if i < 0 else line[:i]


def rtl_files():
    return open(os.path.join(ROOT, "rtl", "core", "files.f")).read().split()


def sites():
    out = []
    for f in rtl_files():
        if f.endswith("rv_pkg.sv"):
            continue
        stack = []          # per `ifdef level: True while inside a formal-only branch
        for ln, line in enumerate(open(os.path.join(ROOT, f)).read().split("\n"), 1):
            s = line.strip()
            m = re.match(r"`(ifdef|ifndef)\s+(\w+)", s)
            if m:
                stack.append(m.group(1) == "ifdef" and m.group(2) in FORMAL_ONLY)
                continue
            if s.startswith("`else") and stack:
                stack[-1] = False
                continue
            if s.startswith("`endif") and stack:
                stack.pop()
                continue
            if any(stack):
                continue
            code = code_part(line)
            if not code.strip() or SKIP.match(code):
                continue
            for name, rx, rep in OPS:
                for m in re.finditer(rx, code):
                    out.append({"file": f, "line": ln, "op": name, "col": m.start(),
                                "len": m.end() - m.start(), "rep": rep, "orig": s})
    return out


def make(work, site):
    if os.path.exists(work):
        shutil.rmtree(work)
    for f in rtl_files():
        os.makedirs(os.path.dirname(os.path.join(work, f)), exist_ok=True)
        shutil.copy(os.path.join(ROOT, f), os.path.join(work, f))
    if site is None:
        return ""
    p = os.path.join(work, site["file"])
    lines = open(p, newline="").read().split("\n")
    L = lines[site["line"] - 1]
    lines[site["line"] - 1] = L[:site["col"]] + site["rep"] + L[site["col"] + site["len"]:]
    open(p, "w", newline="").write("\n".join(lines))
    return lines[site["line"] - 1].strip()


def run_one(mid, site, build, elfs, randoms, spike_logs):
    work = os.path.join(build, "mutants", f"m{mid:03d}")
    mutated = make(work, site)
    rtl = [os.path.join(work, f) for f in rtl_files()]
    obj = os.path.join(work, "obj")
    b = subprocess.run(["verilator", "--binary", "-O2", "-j", "2", "--timing", "-Wno-fatal",
                        "--top-module", "tb_top", "-Mdir", obj, *rtl,
                        os.path.join(ROOT, "tb", "tb_top.sv"), "-o", "Vtb_top"],
                       capture_output=True, text=True)
    res = {"id": mid, "site": site, "mutated": mutated}
    if b.returncode != 0:
        err = next((l for l in (b.stdout + b.stderr).splitlines() if "%Error" in l), "")
        return dict(res, result="INVALID", detail=err[:160])
    sim = os.path.join(obj, "Vtb_top")

    # 1. self-checking tests
    r = subprocess.run([sys.executable, os.path.join(HERE, "run_tests.py"), "--sim", sim,
                        "--work", os.path.join(work, "run"), *elfs], capture_output=True, text=True)
    failed = [l.split()[0] for l in r.stdout.splitlines()
              if len(l.split()) > 1 and l.split()[1] in ("FAIL", "TIMEOUT", "ERROR")]
    if failed:
        shutil.rmtree(obj, ignore_errors=True)
        return dict(res, result="KILLED", by="tests",
                    detail=f"{len(failed)} tests fail, e.g. {', '.join(failed[:3])}")

    # 2. the block's unit testbench
    tb = UNIT_TB.get(os.path.basename(site["file"])) if site else None
    if tb:
        uobj = os.path.join(work, "obj_" + tb)
        ub = subprocess.run(["verilator", "--binary", "-O2", "-j", "2", "--timing", "-Wno-fatal",
                             "--top-module", tb, "-Mdir", uobj, *rtl,
                             os.path.join(ROOT, "tb", "unit", tb + ".sv"), "-o", "V" + tb],
                            capture_output=True, text=True)
        out = ""
        if ub.returncode == 0:
            try:
                out = subprocess.run([os.path.join(uobj, "V" + tb)], capture_output=True,
                                     text=True, timeout=600).stdout
            except subprocess.TimeoutExpired:
                out = ""
        shutil.rmtree(uobj, ignore_errors=True)
        if not any(l.startswith("UNIT PASS") for l in out.splitlines()):
            shutil.rmtree(obj, ignore_errors=True)
            fail = next((l for l in out.splitlines() if "FAIL" in l or "ERROR" in l),
                        "build failed" if ub.returncode else "no UNIT PASS")
            return dict(res, result="KILLED", by="unit", detail=f"{tb}: {fail}"[:160])

    # 3. lockstep with Spike on random programs, AXI stalls 30 %
    for elf in randoms:
        name = os.path.splitext(os.path.basename(elf))[0]
        rw = os.path.join(work, "lock")
        os.makedirs(rw, exist_ok=True)
        hexf = os.path.join(os.path.dirname(elf), name + ".hex")
        trace = os.path.join(rw, name + ".trace")
        try:
            c = subprocess.run([sim, f"+hex={hexf}", f"+tohost={randoms[elf]}", f"+trace={trace}",
                                "+max_cycles=200000", "+quiet", "+axi_stall=30", f"+axi_seed={mid}"],
                               capture_output=True, text=True, timeout=120)
            core_ok = c.returncode == 0
        except subprocess.TimeoutExpired:
            core_ok = False
        cmp = subprocess.run([sys.executable, os.path.join(HERE, "compare_traces.py"), trace,
                              spike_logs[elf]], capture_output=True, text=True)
        if not core_ok or cmp.returncode != 0:
            why = "hangs or fails" if not core_ok else cmp.stdout.splitlines()[0]
            shutil.rmtree(obj, ignore_errors=True)
            return dict(res, result="KILLED", by="lockstep", detail=f"{name}: {why}"[:160])
    shutil.rmtree(obj, ignore_errors=True)
    return dict(res, result="SURVIVED", detail="")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True, help="build directory with directed/, hw/, isa/ ELFs")
    ap.add_argument("--report", required=True)
    ap.add_argument("--count", type=int, default=100)
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 4) // 2))
    ap.add_argument("--random", type=int, default=30, help="random lockstep programs per mutant")
    ap.add_argument("--only", nargs="*", type=int, default=[])
    ap.add_argument("--list", action="store_true", help="list the mutation sites and stop")
    a = ap.parse_args()

    all_sites = sites()
    if a.list:
        for i, s in enumerate(all_sites):
            print(f"{i:4d} {s['file']}:{s['line']} {s['op']:<6} {s['orig']}")
        print(f"{len(all_sites)} sites")
        return 0
    sample = random.Random(SEED).sample(all_sites, min(a.count, len(all_sites)))
    mutants = [(0, None)] + [(i + 1, s) for i, s in enumerate(sample)]
    if a.only:
        mutants = [m for m in mutants if m[0] in a.only]

    elfs = sorted(e for e in glob.glob(os.path.join(a.build, "directed", "*.elf"))
                  + glob.glob(os.path.join(a.build, "hw", "*.elf"))
                  + glob.glob(os.path.join(a.build, "isa", "*.elf"))
                  if os.path.splitext(os.path.basename(e))[0] not in BY_DESIGN)
    if not elfs:
        sys.exit("build the directed, hw and isa tests first (make directed hw isa)")

    # random programs and their Spike logs, once for all mutants
    rdir = os.path.join(a.build, "mutants", "random")
    os.makedirs(rdir, exist_ok=True)
    randoms, spike_logs = {}, {}
    for seed in range(5001, 5001 + a.random):
        elf = lockstep.build_random(seed, rdir)
        name = os.path.splitext(os.path.basename(elf))[0]
        binf, hexf = os.path.join(rdir, name + ".bin"), os.path.join(rdir, name + ".hex")
        subprocess.run(["riscv64-unknown-elf-objcopy", "-O", "binary", elf, binf], check=True)
        subprocess.run([sys.executable, os.path.join(HERE, "elf2hex.py"), binf, hexf], check=True)
        nm = subprocess.run(["riscv64-unknown-elf-nm", elf], capture_output=True, text=True).stdout
        randoms[elf] = next(l.split()[0] for l in nm.splitlines() if l.endswith(" tohost"))
        spike_logs[elf] = os.path.join(rdir, name + ".spike")
        subprocess.run([lockstep.SPIKE] + lockstep.SPIKE_FLAGS + [f"--log={spike_logs[elf]}", elf],
                       capture_output=True, check=True, timeout=600)

    results = []
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        futs = {ex.submit(run_one, mid, s, a.build, elfs, randoms, spike_logs): mid
                for mid, s in mutants}
        for f in cf.as_completed(futs):
            r = f.result()
            results.append(r)
            s = r["site"]
            where = f"{s['file'].split('/')[-1]}:{s['line']} {s['op']}" if s else "unmutated"
            print(f"m{r['id']:03d} {where:<30} {r['result']:<9} {r['detail']}", flush=True)
    results.sort(key=lambda r: r["id"])

    sanity = next((r for r in results if r["id"] == 0), None)
    rows = [f"{'id':<5} {'site':<34} {'result':<9} detail / mutated line"]
    for r in results:
        s = r["site"]
        where = f"{s['file'].split('/')[-1]}:{s['line']} {s['op']}" if s else "(unmutated copy)"
        rows.append(f"m{r['id']:03d} {where:<34} {r['result']:<9} {r['detail']}")
        if r["result"] == "SURVIVED" and s:
            rows.append(f"{'':<5} was: {s['orig']}")
            rows.append(f"{'':<5} now: {r['mutated']}")
            rows.append(f"{'':<5} why: {note_for(s) or 'NOT ANALYSED: a gap in the tests?'}")
    counted = [r for r in results if r["id"] != 0 and r["result"] != "INVALID"]
    killed = [r for r in counted if r["result"] == "KILLED"]
    notes = [note_for(r["site"]) or "" for r in counted if r["result"] == "SURVIVED"]
    by = {k: sum(1 for r in killed if r.get("by") == k) for k in ("tests", "unit", "lockstep")}
    summary = (f"{len(killed)} of {len(counted)} valid mutants killed "
               f"({100.0 * len(killed) / max(1, len(counted)):.1f} %): {by['tests']} by the "
               f"self-checking tests, {by['unit']} by a unit testbench, {by['lockstep']} only by "
               f"lockstep with Spike; "
               f"{len(counted) - len(killed)} survived ("
               f"{sum(1 for n in notes if n.startswith(EQUIV))} equivalent, "
               f"{sum(1 for n in notes if n.startswith(PERF))} performance only, "
               f"{sum(1 for n in notes if n.startswith('not observable'))} not observable, "
               f"{sum(1 for n in notes if not n)} not analysed); "
               f"{sum(1 for r in results if r['result'] == 'INVALID')} invalid (did not build); "
               f"{len(all_sites)} sites in all, seed {SEED}")
    if sanity:
        summary += f"; unmutated copy: {'passes' if sanity['result'] == 'SURVIVED' else 'FAILS'}"
    with open(a.report, "w", newline="\n") as f:
        f.write("\n".join(rows + ["", summary]) + "\n")
    with open(os.path.splitext(a.report)[0] + ".json", "w") as f:
        json.dump(results, f, indent=1)
    print(summary)
    return 0 if sanity is None or sanity["result"] == "SURVIVED" else 1


if __name__ == "__main__":
    sys.exit(main())
