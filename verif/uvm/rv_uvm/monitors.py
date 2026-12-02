"""Passive monitors: the RVFI retire port and the per-cycle coverage events.

Everything is sampled at the falling clock edge, when the values the design
will present at the next rising edge are stable (under cocotb a read right
after a rising edge returns the value from before the edge).
"""
from collections import Counter
from dataclasses import dataclass

import cocotb
from cocotb.triggers import FallingEdge
from pyuvm import uvm_analysis_port, uvm_component

# bit numbers of uvm_top.cov_ev
EV_FREEZE, EV_LOAD_USE, EV_DIV_STALL, EV_MISPREDICT, EV_TRAP_REDIRECT, EV_FENCE_I = range(6)
EV_FWD_M1, EV_FWD_M2, EV_FWD_W1, EV_FWD_W2 = range(6, 10)
EV_BP_UPD, EV_BP_IS_BR, EV_BP_TAKEN, EV_BP_PRED_TAKEN = range(10, 14)
EV_IC_MISS, EV_DC_LD_HIT, EV_DC_LD_MISS, EV_DC_LD_UNC, EV_DC_ST_GO, EV_DC_ST_BLOCK = range(14, 20)
EV_WB_SHIFT = 20


@dataclass
class Retire:
    cycle: int
    order: int
    insn: int
    trap: bool
    intr: bool
    rs1_addr: int
    rs2_addr: int
    rs1_rdata: int
    rs2_rdata: int
    rd_addr: int
    rd_wdata: int
    pc_rdata: int
    pc_wdata: int
    mem_addr: int
    mem_rmask: int
    mem_wmask: int
    mem_rdata: int
    mem_wdata: int


class RvfiMonitor(uvm_component):
    """Writes one Retire per retired (or trapped) instruction to ap, and counts
    the distinct cov_ev patterns of the program in `events`."""

    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)
        self.events = Counter()
        self.cycles = 0

    def start_program(self):
        self.events = Counter()
        self.cycles = 0

    async def run_phase(self):
        d = cocotb.top
        clk, rst_n, valid, ev = d.clk, d.rst_n, d.rvfi_valid, d.cov_ev
        while True:
            await FallingEdge(clk)
            if not int(rst_n.value):
                continue
            self.cycles += 1
            self.events[int(ev.value)] += 1
            if int(valid.value):
                self.ap.write(Retire(
                    self.cycles, int(d.rvfi_order.value), int(d.rvfi_insn.value),
                    bool(int(d.rvfi_trap.value)), bool(int(d.rvfi_intr.value)),
                    int(d.rvfi_rs1_addr.value), int(d.rvfi_rs2_addr.value),
                    int(d.rvfi_rs1_rdata.value), int(d.rvfi_rs2_rdata.value),
                    int(d.rvfi_rd_addr.value), int(d.rvfi_rd_wdata.value),
                    int(d.rvfi_pc_rdata.value), int(d.rvfi_pc_wdata.value),
                    int(d.rvfi_mem_addr.value), int(d.rvfi_mem_rmask.value),
                    int(d.rvfi_mem_wmask.value), int(d.rvfi_mem_rdata.value),
                    int(d.rvfi_mem_wdata.value)))
