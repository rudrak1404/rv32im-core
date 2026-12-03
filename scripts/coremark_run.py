#!/usr/bin/env python3
"""Run CoreMark (tests/coremark) on the simulated core and check its results.

CoreMark checks itself: for the standard performance-run seeds it compares
the list, matrix and state CRCs with known values. A simulation runs far
shorter than the 10 s CoreMark asks for, so CoreMark also prints "ERROR! Must
execute for at least 10 secs" and "Errors detected"; that one error is
expected here and is not a failure. Everything else is:

  PASS  the program ran to the end (tohost = 1, no trap), the run is the 2K
        performance run, the three CRCs match the reference values, and no
        other error line was printed

The score is CoreMark/MHz = iterations * 10^6 / ticks (one tick = one clock
cycle, from the cycle CSR). It is NOT a certified CoreMark score.

Usage:
  coremark_run.py --sim <Vtb_top> --elf <coremark.elf> --work <dir>
                  --report <file> --label <text> [--simarg +axi_stall=30 ...]
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run_tests import run_one  # noqa: E402

# CoreMark's reference CRCs for the 2K performance run (seeds 0, 0, 0x66),
# third_party/coremark/core_main.c, index 3 of the *_known_crc tables
KNOWN = {"crclist": 0xE714, "crcmatrix": 0x1FD7, "crcstate": 0x8E3A}
EXPECTED_ERROR = "ERROR! Must execute for at least 10 secs for a valid result!"


def field(text: str, name: str):
    m = re.search(rf"^{re.escape(name)}\s*:\s*(\S+)", text, re.M)
    return m.group(1) if m else None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", required=True)
    ap.add_argument("--elf", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--label", required=True)
    ap.add_argument("--max-cycles", type=int, default=50_000_000)
    ap.add_argument("--simarg", action="append", default=[])
    ap.add_argument("--timeout", type=int, default=6 * 3600, help="seconds (gate level is slow)")
    a = ap.parse_args()

    os.makedirs(a.work, exist_ok=True)
    status, cycles, instret, note = run_one(a.sim, a.elf, a.work, a.max_cycles, False, a.simarg,
                                            timeout=a.timeout)
    name = os.path.splitext(os.path.basename(a.elf))[0]
    with open(os.path.join(a.work, name + ".log")) as f:
        text = f.read()

    problems = []
    if status != "PASS":
        problems.append(f"simulation {status} {note}".strip())
    if "2K performance run parameters for coremark." not in text:
        problems.append("not the 2K performance run (seeds)")
    crcs = {}
    for key, want in KNOWN.items():
        got = field(text, f"[0]{key}")
        crcs[key] = got
        if got is None or int(got, 16) != want:
            problems.append(f"{key} {got} (reference 0x{want:04x})")
    for line in text.splitlines():
        if "ERROR" in line and line.strip() != EXPECTED_ERROR:
            problems.append(line.strip())

    ticks = field(text, "Total ticks")
    iters = field(text, "Iterations")
    score = None
    if ticks and iters and int(ticks) > 0:
        score = int(iters) * 1e6 / int(ticks)
    crcfinal = field(text, "[0]crcfinal")

    verdict = "PASS" if not problems else "FAIL"
    lines = [
        f"CoreMark on {a.label}: {verdict}",
        f"  iterations {iters}, ticks (cycles in the timed part) {ticks}",
        f"  CoreMark/MHz {score:.3f}" if score else "  CoreMark/MHz -",
        f"  whole run: {cycles} cycles" + (f", {instret} instructions" if instret else ""),
        f"  crclist {crcs['crclist']}, crcmatrix {crcs['crcmatrix']}, crcstate {crcs['crcstate']}"
        f" (reference 0xe714, 0x1fd7, 0x8e3a), crcfinal {crcfinal}",
        f"  compiler {field(text, 'Compiler version')}, flags {field(text, 'Compiler flags')}",
        "  not a certified CoreMark score: a simulation, far shorter than the 10 s CoreMark asks for",
    ]
    lines += [f"  problem: {p}" for p in problems]
    report = "\n".join(lines) + "\n"
    print(report, end="")
    os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
    with open(a.report, "w") as f:
        f.write(report)
    return 0 if verdict == "PASS" else 1


if __name__ == "__main__":
    sys.exit(main())
