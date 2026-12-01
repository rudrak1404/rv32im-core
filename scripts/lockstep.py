#!/usr/bin/env python3
"""Run programs on the core and on Spike and compare the retire traces.

Two modes:
  lockstep.py --elf a.elf b.elf ...           existing test programs
  lockstep.py --random N [--first-seed S]     N generated programs (gen_random.py)

Writes a summary table to --report and exits nonzero on any mismatch.
"""
import argparse
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SPIKE = os.environ.get("SPIKE", os.path.expanduser("~/riscv-tools/spike/bin/spike"))
ISA = "rv32im_zicsr_zifencei"
CC = ["riscv64-unknown-elf-gcc", f"-march={ISA}", "-mabi=ilp32", "-static",
      "-mcmodel=medany", "-fvisibility=hidden", "-nostdlib", "-nostartfiles"]
RT = os.path.join(ROOT, "third_party", "riscv-tests")

# Spike configured like the core (docs/spec.md): machine mode only, no PMP,
# no debug triggers, WFI as a no-op, cycle/instret counters present.
SPIKE_FLAGS = [f"--isa={ISA}_zicntr", "--priv=m", "--pmpregions=0", "--triggers=0",
               "--wfi-as-nop", "-m0x80000000:0x10000000", "--log-commits"]


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def build_random(seed, work):
    src = os.path.join(work, f"rand_{seed}.S")
    elf = os.path.join(work, f"rand_{seed}.elf")
    run([sys.executable, os.path.join(HERE, "gen_random.py"), str(seed), src], check=True)
    r = run(CC + [f"-I{RT}/env/p", f"-I{RT}/isa/macros/scalar", f"-T{RT}/env/p/link.ld",
                  src, "-o", elf])
    if r.returncode != 0:
        raise RuntimeError(f"seed {seed} did not assemble:\n{r.stderr[-1500:]}")
    return elf


def one(sim, elf, work, simargs=()):
    name = os.path.splitext(os.path.basename(elf))[0]
    hexf = os.path.join(work, name + ".hex")
    binf = os.path.join(work, name + ".bin")
    trace = os.path.join(work, name + ".trace")
    slog = os.path.join(work, name + ".spike")
    run(["riscv64-unknown-elf-objcopy", "-O", "binary", elf, binf], check=True)
    run([sys.executable, os.path.join(HERE, "elf2hex.py"), binf, hexf], check=True)
    nm = run(["riscv64-unknown-elf-nm", elf], check=True).stdout
    tohost = next(l.split()[0] for l in nm.splitlines() if l.endswith(" tohost"))

    core = run([sim, f"+hex={hexf}", f"+tohost={tohost}", f"+trace={trace}",
                "+max_cycles=5000000", "+quiet", *simargs], timeout=600)
    core_ok = core.returncode == 0
    spike = run([SPIKE] + SPIKE_FLAGS + [f"--log={slog}", elf], timeout=600)
    spike_ok = spike.returncode == 0

    cmp = run([sys.executable, os.path.join(HERE, "compare_traces.py"), trace, slog])
    out = cmp.stdout.strip().splitlines()
    n = int(out[0].split()[1]) if cmp.returncode == 0 else 0
    detail = "" if cmp.returncode == 0 else " | ".join(out[:1] + out[-2:])
    status = "MATCH" if cmp.returncode == 0 else "MISMATCH"
    return name, status, n, core_ok, spike_ok, detail


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--report")
    ap.add_argument("--elf", nargs="*", default=[])
    ap.add_argument("--random", type=int, default=0)
    ap.add_argument("--first-seed", type=int, default=1)
    ap.add_argument("--simarg", action="append", default=[],
                    help="extra simulator argument, e.g. +axi_stall=30")
    ap.add_argument("--known", action="append", default=[],
                    help="name=reason: an expected difference from Spike (spec choice)")
    a = ap.parse_args()
    os.makedirs(a.work, exist_ok=True)

    elfs = list(a.elf)
    for seed in range(a.first_seed, a.first_seed + a.random):
        elfs.append(build_random(seed, a.work))

    known = dict(k.split("=", 1) for k in a.known)
    rows, bad, total, nknown = [], 0, 0, 0
    for elf in elfs:
        name, status, n, core_ok, spike_ok, detail = one(a.sim, elf, a.work, a.simarg)
        total += n
        if status != "MATCH" and name in known:
            status, detail = "KNOWN", known[name] + " | " + detail
            nknown += 1
        elif status != "MATCH":
            bad += 1
            print(f"{name}: {status} {detail}", flush=True)
        rows.append(f"{name:<28} {status:<9} {n:>8}  core_exit={'ok' if core_ok else 'FAIL'} "
                    f"spike_exit={'ok' if spike_ok else 'FAIL'}  {detail}")

    summary = (f"{len(elfs) - bad - nknown} of {len(elfs)} programs match Spike, "
               f"{total} instructions compared, {bad} mismatches, "
               f"{nknown} known spec differences")
    text = "\n".join(rows + ["", summary])
    if a.report:
        with open(a.report, "w", newline="\n") as f:
            f.write(text + "\n")
    print(summary)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
