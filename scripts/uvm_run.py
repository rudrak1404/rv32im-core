#!/usr/bin/env python3
"""Run programs through the pyuvm testbench (verif/uvm) and report coverage.

  uvm_run.py --work DIR [--elf a.elf ...] [--random N --first-seed S]
             [--stall 0 30 60] [--config 1:2048:2048 0:64:64]
             [--no-spike NAME ...] [--known NAME=REASON ...] [--rtl DIR]
             [--jobs J] [--report R] [--cov-report C] [--cov-db Y]

Steps: build each program's image and Spike log (scripts/lockstep.py's
Spike settings), build uvm_top with Verilator once per design configuration,
deal the programs over the configurations and AXI stall rates in turn, split
them into J shards that run in parallel (one simulator process each, the
programs one after the other with a reset in between), then merge the shard
results and coverage databases into the reports.

Run it with the Python of ~/riscv-tools/verif-venv (cocotb, pyuvm,
cocotb-coverage); make uvm does that.
"""
import argparse
import concurrent.futures as cf
import json
import os
import subprocess
import sys
import time

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import lockstep  # noqa: E402  (Spike flags, random program builder)

TOOLS = os.path.expanduser(os.environ.get("TOOLS", "~/riscv-tools"))


def prepare(elf, work, spike):
    name = os.path.splitext(os.path.basename(elf))[0]
    image = os.path.join(work, name + ".bin")
    subprocess.run(["riscv64-unknown-elf-objcopy", "-O", "binary", elf, image], check=True)
    nm = subprocess.run(["riscv64-unknown-elf-nm", elf], capture_output=True, text=True,
                        check=True).stdout
    tohost = next(l.split()[0] for l in nm.splitlines() if l.endswith(" tohost"))
    log, spike_exit = None, None
    if spike:
        log = os.path.join(work, name + ".spike")
        r = subprocess.run([lockstep.SPIKE] + lockstep.SPIKE_FLAGS + [f"--log={log}", elf],
                           capture_output=True, text=True, timeout=600)
        # as in make lockstep, a program that fails on Spike too (a test of a
        # feature both leave out, e.g. PMP) is still compared per instruction
        spike_exit = r.returncode
    return {"name": name, "image": image, "tohost": tohost, "spike": log, "spike_exit": spike_exit}


def runner():
    os.environ["PATH"] = os.path.join(TOOLS, "verilator", "bin") + os.pathsep + os.environ["PATH"]
    from cocotb_tools.runner import get_runner
    return get_runner("verilator")


def build(sim_dir, params, rtl_dir):
    """rtl_dir: the rtl/ tree to build (a mutated copy for negative controls)."""
    rtl = open(os.path.join(ROOT, "rtl", "core", "files.f")).read().split()
    sources = ([os.path.join(rtl_dir, f.split("/", 1)[1]) for f in rtl]
               + [os.path.join(ROOT, "verif", "uvm", "uvm_top.sv")])
    runner().build(sources=sources, hdl_toplevel="uvm_top", build_dir=sim_dir, parameters=params,
                   build_args=["--assert", "-Wno-fatal", "-Wno-DECLFILENAME", "-O3"],
                   log_file=os.path.join(sim_dir, "build.log"))


def run_shard(sim_dir, shard_dir, manifest):
    os.makedirs(shard_dir, exist_ok=True)
    man = os.path.join(shard_dir, "manifest.json")
    with open(man, "w") as f:
        json.dump(manifest, f)
    env = {"RV_MANIFEST": man, "RV_RESULTS": os.path.join(shard_dir, "results.json"),
           "RV_COVERAGE": os.path.join(shard_dir, "coverage.yml"),
           "PYTHONPATH": os.path.join(ROOT, "verif", "uvm")}
    sys.path.insert(0, env["PYTHONPATH"])
    runner().test(test_module="rv_uvm.test", hdl_toplevel="uvm_top", hdl_toplevel_lang="verilog",
                  build_dir=sim_dir,
                  test_dir=shard_dir, extra_env=env,
                  results_xml=os.path.join(shard_dir, "results.xml"),
                  log_file=os.path.join(shard_dir, "sim.log"))
    if not os.path.exists(env["RV_RESULTS"]):
        tail = open(os.path.join(shard_dir, "sim.log"), errors="replace").read()[-3000:]
        raise RuntimeError(f"shard {shard_dir} produced no results:\n{tail}")
    return json.load(open(env["RV_RESULTS"])), env["RV_COVERAGE"]


def merge_coverage(files):
    """Sum the bin hits of every cover point and cross over the shards."""
    leaves = {}
    for path in files:
        for name, item in yaml.safe_load(open(path)).items():
            if "bins:_hits" not in item:
                continue
            leaf = leaves.setdefault(name, {"at_least": item["at_least"], "bins": {}})
            for b, h in item["bins:_hits"].items():
                leaf["bins"][b] = leaf["bins"].get(b, 0) + h
    return leaves


def coverage_text(leaves):
    """Coverage per group and in total; waived bins (rv_uvm/waivers.py) are
    listed with their reason and left out of the percentages."""
    sys.path.insert(0, os.path.join(ROOT, "verif", "uvm"))
    from rv_uvm.waivers import WAIVERS

    def bins(name):
        return {b: h for b, h in leaves[name]["bins"].items() if (name, b) not in WAIVERS}

    def covered(name):
        return sum(1 for h in bins(name).values() if h >= leaves[name]["at_least"])

    groups = {}
    for name in leaves:
        g = ".".join(name.split(".")[:2])
        c, s = groups.get(g, (0, 0))
        groups[g] = (c + covered(name), s + len(bins(name)))
    tc = sum(c for c, _ in groups.values())
    ts = sum(s for _, s in groups.values())
    waived = [(n, b) for n in sorted(leaves) for b in leaves[n]["bins"] if (n, b) in WAIVERS]
    out = [f"functional coverage: {100.0 * tc / ts:.1f} % ({tc} of {ts} bins; "
           f"{len(waived)} more waived)", ""]
    out.append(f"{'group':<12} {'bins':>6} {'covered':>8} {'percent':>8}")
    for g in sorted(groups):
        c, s = groups[g]
        out.append(f"{g:<12} {s:>6} {c:>8} {100.0 * c / max(1, s):>7.1f}%")
    out += ["", "cover points and crosses:"]
    for name in sorted(leaves):
        out.append(f"  {name:<36} {covered(name):>4} of {len(bins(name)):<4}")
    out += ["", "bins not hit:"]
    holes = 0
    for name in sorted(leaves):
        for b, h in bins(name).items():
            if h < leaves[name]["at_least"]:
                out.append(f"  {name}: {b}")
                holes += 1
    if not holes:
        out.append("  none")
    out += ["", "waived (cannot be hit):"]
    for n, b in waived:
        out.append(f"  {n}: {b} (hits {leaves[n]['bins'][b]}): {WAIVERS[(n, b)]}")
    return "\n".join(out) + "\n", 100.0 * tc / ts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--elf", nargs="*", default=[])
    ap.add_argument("--random", type=int, default=0)
    ap.add_argument("--first-seed", type=int, default=1)
    ap.add_argument("--stall", nargs="*", type=int, default=[0],
                    help="AXI stall percentages, assigned to the programs in turn")
    ap.add_argument("--no-spike", nargs="*", default=[],
                    help="programs Spike cannot model (checked by their own exit code)")
    ap.add_argument("--known", action="append", default=[],
                    help="NAME=REASON: an expected difference from Spike (spec choice)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--max-cycles", type=int, default=2_000_000)
    ap.add_argument("--config", nargs="*", default=["1:2048:2048"],
                    help="design configurations BPRED:ICACHE_BYTES:DCACHE_BYTES, "
                         "assigned to the programs in turn")
    ap.add_argument("--rtl", default=os.path.join(ROOT, "rtl"),
                    help="RTL tree to build (default: this repository's rtl/)")
    ap.add_argument("--report")
    ap.add_argument("--cov-report")
    ap.add_argument("--cov-db", help="write the merged coverage (YAML) here")
    a = ap.parse_args()
    t0 = time.time()
    work = os.path.abspath(a.work)
    progs = os.path.join(work, "programs")
    os.makedirs(progs, exist_ok=True)

    elfs = list(a.elf)
    for seed in range(a.first_seed, a.first_seed + a.random):
        elfs.append(lockstep.build_random(seed, progs))
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        programs = list(ex.map(lambda e: prepare(
            e, progs, os.path.splitext(os.path.basename(e))[0] not in a.no_spike), elfs))
    for i, p in enumerate(programs):
        p["stall"] = a.stall[i % len(a.stall)]
        p["config"] = a.config[i % len(a.config)]
        p["seed"] = i + 1

    sims = {}
    for c in a.config:
        b, ic, dc = (int(x) for x in c.split(":"))
        sims[c] = os.path.join(work, f"sim-b{b}i{ic}d{dc}")
        build(sims[c], {"BPRED": b, "ICACHE_BYTES": ic, "DCACHE_BYTES": dc},
              os.path.abspath(a.rtl))

    # per configuration: longest programs first, dealt round robin over that
    # configuration's share of the jobs, so the shards end together
    shards = []
    for c in a.config:
        mine = sorted((p for p in programs if p["config"] == c),
                      key=lambda p: -os.path.getsize(p["image"]))
        n = max(1, min(len(mine), round(a.jobs * len(mine) / max(1, len(programs)))))
        shards += [(sims[c], mine[i::n]) for i in range(n) if mine[i::n]]
    results, covs = [], []
    with cf.ProcessPoolExecutor(min(a.jobs, len(shards))) as ex:
        futs = [ex.submit(run_shard, sim, os.path.join(work, f"shard{i}"),
                          {"max_cycles": a.max_cycles, "programs": s})
                for i, (sim, s) in enumerate(shards)]
        for f in futs:
            r, c = f.result()
            results += r
            covs.append(c)
    cfg_of = {p["name"]: p["config"] for p in programs}
    spike_fail = {p["name"] for p in programs if p["spike_exit"]}

    known = dict(k.split("=", 1) for k in a.known)
    bad = nknown = 0
    rows = []
    for r in sorted(results, key=lambda r: r["name"]):
        st, detail = r["status"], r["detail"].replace("\n", " | ")
        if r["name"] in spike_fail:
            detail = "(fails on Spike too) " + detail
        if st != "PASS" and r["name"] in known:
            st, detail, nknown = "KNOWN", known[r["name"]] + " | " + detail, nknown + 1
        elif st != "PASS":
            bad += 1
        cmp = "-" if r["compared"] is None else r["compared"]
        rows.append(f"{r['name']:<34} {st:<8} cfg={cfg_of[r['name']]:<12} stall={r['stall']:<3} "
                    f"cycles={r['cycles']:<8} retired={r['retired']:<7} vs_spike={cmp:<7} "
                    f"{detail}")
    insns = sum(r["compared"] or 0 for r in results)
    summary = (f"{len(results) - bad - nknown} of {len(results)} programs pass, "
               f"{insns} instructions compared with Spike, {bad} failures, "
               f"{nknown} known spec differences ({time.time() - t0:.0f} s)")
    leaves = merge_coverage(covs)
    cov_text, pct = coverage_text(leaves)
    if a.report:
        with open(a.report, "w", newline="\n") as f:
            f.write("\n".join(rows + ["", summary, cov_text.splitlines()[0]]) + "\n")
    if a.cov_report:
        with open(a.cov_report, "w", newline="\n") as f:
            f.write(cov_text)
    if a.cov_db:
        with open(a.cov_db, "w") as f:
            yaml.safe_dump(leaves, f)
    for row in rows:
        if " PASS " not in row:
            print(row)
    print(summary)
    print(cov_text.splitlines()[0])
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
