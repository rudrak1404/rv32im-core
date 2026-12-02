"""Scoreboard: every retired instruction against Spike, plus the RVFI checks.

Per program the expected stream is Spike's --log-commits output, parsed by
scripts/compare_traces.py (same rules as make lockstep: Spike does not log
trapped instructions, and reads of the ID, counter and performance CSRs may
differ in value). On top of the comparison, the checks of tb/tb_top.sv: each
retired PC is the previous instruction's next PC, each reported source
operand is the architectural value, x0 is never reported as written.
"""
import os
import sys
from collections import deque

import cocotb
from cocotb.triggers import Event
from pyuvm import uvm_subscriber

from .memory import BASE

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "..", "scripts"))
from compare_traces import masked_read, parse, show  # noqa: E402


class ProgramState:
    """End-of-program bookkeeping shared by the scoreboard and the AXI agent:
    the program ends when its tohost store has retired and reached memory,
    or at the first failure."""

    def __init__(self, tohost):
        self.tohost_word = tohost & ~3
        self.exit_seen = False
        self.exit_value = None
        self.bus_tohost = False
        self.failure = None
        self.done = Event()

    def retired_exit(self, value):
        self.exit_seen, self.exit_value = True, value
        self._check()

    def bus_tohost_done(self):
        self.bus_tohost = True
        self._check()

    def fail(self, msg):
        if self.failure is None:
            self.failure = msg
        self.done.set()

    def _check(self):
        if self.exit_seen and self.bus_tohost:
            self.done.set()


def first_lane(mask):
    for i in range(4):
        if mask >> i & 1:
            return i
    return 0


def record(r):
    """The core's retire in compare_traces.py's record format."""
    mem = None
    if r.mem_rmask:
        mem = ((r.mem_addr + first_lane(r.mem_rmask)) & 0xFFFFFFFF, None)
    elif r.mem_wmask:
        o = first_lane(r.mem_wmask)
        n = bin(r.mem_wmask).count("1")
        mem = ((r.mem_addr + o) & 0xFFFFFFFF, (r.mem_wdata >> (8 * o)) & ((1 << (8 * n)) - 1))
    return {"pc": r.pc_rdata, "insn": r.insn,
            "rd": (r.rd_addr, r.rd_wdata) if r.rd_addr else None, "mem": mem}


class Scoreboard(uvm_subscriber):

    def build_phase(self):
        self.state = None

    def start_program(self, state, spike_log):
        self.state = state
        self.expected = parse(spike_log, BASE) if spike_log else None
        self.idx = 0
        self.masked = 0
        self.retired = 0
        self.shadow = [0] * 32
        self.expect_pc = BASE
        self.recent = deque(maxlen=4)

    def fail(self, msg):
        ctx = "".join(f"\n   ok    {show(c)}" for c in self.recent)
        self.state.fail(msg + ctx)

    def write(self, r):
        st = self.state
        if st is None or st.failure is not None:
            return
        if not r.trap:
            self.retired += 1

        if r.pc_rdata != self.expect_pc:
            return self.fail(f"pc 0x{r.pc_rdata:08x} retired, expected 0x{self.expect_pc:08x}")
        self.expect_pc = r.pc_wdata
        for name, a, v in (("rs1", r.rs1_addr, r.rs1_rdata), ("rs2", r.rs2_addr, r.rs2_rdata)):
            if a and v != self.shadow[a]:
                return self.fail(f"pc 0x{r.pc_rdata:08x} {name} x{a} = 0x{v:08x}, "
                                 f"architectural value 0x{self.shadow[a]:08x}")
        if r.rd_addr == 0 and r.rd_wdata != 0:
            return self.fail(f"pc 0x{r.pc_rdata:08x}: rd_wdata nonzero with rd_addr 0")
        if r.rd_addr:
            self.shadow[r.rd_addr] = r.rd_wdata

        if st.exit_seen or r.trap:
            return
        c = record(r)
        if self.expected is not None:
            if self.idx >= len(self.expected):
                return self.fail(f"Spike trace ended after {len(self.expected)} instructions; "
                                 f"core retired {show(c)}")
            s = self.expected[self.idx]
            if (c["pc"], c["insn"], c["rd"], c["mem"]) != (s["pc"], s["insn"], s["rd"], s["mem"]):
                if masked_read(c, s):
                    self.masked += 1
                else:
                    return self.fail(f"mismatch at instruction {self.idx}\n"
                                     f"   core  {show(c)}\n   spike {show(s)}")
            self.idx += 1
        self.recent.append(c)

        if r.mem_wmask and r.mem_addr == st.tohost_word and r.mem_wdata != 0:
            st.retired_exit(r.mem_wdata)
