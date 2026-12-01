#!/usr/bin/env python3
"""Compare the core's retire trace with Spike's --log-commits output.

Both traces are parsed into one record per retired instruction:
(pc, instruction, register write, memory access). Spike's boot ROM (before
the first instruction at the reset PC) and its CSR side-effect tokens are
ignored; instructions the core marks "trap" are skipped, because Spike does
not log an instruction that raises an exception (the trap is still checked:
the handler's reads of mcause / mepc / mtval appear as register writes).

The comparison runs to the end of the core's trace (the core stops a few
cycles after the pass/fail write; Spike may run a little further).

Allowed difference: the value read from mvendorid, marchid or mimpid
(implementation-defined; Spike reports its own marchid, 5), from a cycle or
instret counter (Spike counts its boot ROM, and its mcycle equals minstret) or
from the performance monitor CSRs (Spike reads them as 0).
Every other field of that instruction must still match.

Exit 0 if every record matches, 1 on the first mismatch (printed with
context), 2 on a usage or parse problem.

Usage: compare_traces.py <core.trace> <spike.log> [--start 0x80000000]
"""
import argparse
import re
import sys

LINE = re.compile(r"core\s+\d+:\s+\d\s+0x([0-9a-f]+)\s+\(0x([0-9a-f]+)\)(.*)")
REG = re.compile(r"\bx(\d+)\s+0x([0-9a-f]+)")
MEM = re.compile(r"\bmem\s+0x([0-9a-f]+)(?:\s+0x([0-9a-f]+))?")


def parse(path, start):
    recs, started = [], False
    with open(path, errors="replace") as f:
        for n, line in enumerate(f, 1):
            m = LINE.match(line.strip())
            if not m:
                continue
            pc = int(m.group(1), 16) & 0xFFFFFFFF
            if not started:
                if pc != start:
                    continue
                started = True
            rest = m.group(3)
            if rest.strip() == "trap":
                continue
            reg = REG.search(rest)
            mem = MEM.search(rest)
            recs.append({
                "line": n,
                "pc": pc,
                "insn": int(m.group(2), 16),
                "rd": (int(reg.group(1)), int(reg.group(2), 16) & 0xFFFFFFFF) if reg else None,
                "mem": (int(mem.group(1), 16) & 0xFFFFFFFF,
                        int(mem.group(2), 16) if mem.group(2) else None) if mem else None,
            })
    return recs


# Reads whose value may legitimately differ from Spike:
#   implementation-defined IDs (mvendorid, marchid, mimpid);
#   counters (mcycle, minstret, cycle, instret and the high halves): Spike's
#   counts include its boot ROM and its mcycle equals minstret. Programs check
#   counter differences, which are computed by later instructions and compared.
#   performance monitor (mhpmcounter3-31[h], mhpmevent3-31): this core counts
#   mispredictions and cache misses; Spike reads them as 0.
MASKED_CSRS = ({0xF11, 0xF12, 0xF13,
                0xB00, 0xB02, 0xB80, 0xB82, 0xC00, 0xC02, 0xC80, 0xC82}
               | set(range(0xB03, 0xB20)) | set(range(0xB83, 0xBA0))
               | set(range(0x323, 0x340)))


def masked_read(c, s):
    """Same CSR read of a masked register, only the value differs."""
    insn = c["insn"]
    is_csr_read = (insn & 0x7F) == 0x73 and ((insn >> 12) & 0x7) != 0
    return (is_csr_read and (insn >> 20) in MASKED_CSRS and
            (c["pc"], c["insn"], c["mem"]) == (s["pc"], s["insn"], s["mem"]) and
            c["rd"] and s["rd"] and c["rd"][0] == s["rd"][0])


def show(r):
    s = f"pc 0x{r['pc']:08x} insn 0x{r['insn']:08x}"
    if r["rd"]:
        s += f" x{r['rd'][0]}=0x{r['rd'][1]:08x}"
    if r["mem"]:
        s += f" mem 0x{r['mem'][0]:08x}" + (f" 0x{r['mem'][1]:x}" if r["mem"][1] is not None else "")
    return s


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("core")
    ap.add_argument("spike")
    ap.add_argument("--start", default="0x80000000")
    a = ap.parse_args()
    start = int(a.start, 16)

    core = parse(a.core, start)
    spike = parse(a.spike, start)
    if not core or not spike:
        print(f"parse problem: core {len(core)} records, spike {len(spike)} records")
        return 2

    allowed = 0
    for i, c in enumerate(core):
        if i >= len(spike):
            print(f"MISMATCH: Spike trace ended after {len(spike)} instructions")
            return 1
        s = spike[i]
        if (c["pc"], c["insn"], c["rd"], c["mem"]) != (s["pc"], s["insn"], s["rd"], s["mem"]):
            if masked_read(c, s):
                allowed += 1
                continue
            print(f"MISMATCH at instruction {i}")
            for j in range(max(0, i - 4), i):
                print(f"   ok    {show(core[j])}")
            print(f"   core  {show(c)}   (trace line {c['line']})")
            print(f"   spike {show(s)}   (log line {s['line']})")
            return 1

    note = f" ({allowed} masked ID/counter reads differ)" if allowed else ""
    print(f"MATCH {len(core)} instructions{note}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
