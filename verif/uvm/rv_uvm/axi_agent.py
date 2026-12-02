"""AXI4-Lite slave agent: a reactive responder with a monitor port.

The responder behaves cycle for cycle like the slave in tb/tb_top.sv: one
read and one write at a time (all the master issues), and every ready or
valid it drives can be held back at random (stall_pct percent per decision
and cycle). It also checks the master's side of the protocol: a valid, once
raised, stays with a stable payload until its handshake.

Timing: at each falling edge the agent applies what happened at the previous
rising edge (the master's outputs sampled half a cycle earlier with the
slave's outputs that edge saw), then drives its new outputs, which the design
samples at the next rising edge. That is the registered slave of tb_top.sv;
the master has no combinational path from these inputs to its outputs.
"""
import random
from dataclasses import dataclass

import cocotb
from cocotb.triggers import FallingEdge
from pyuvm import uvm_analysis_port, uvm_component

OKAY, DECERR = 0, 3


@dataclass
class AxiTxn:
    kind: str        # "read" or "write"
    addr: int
    data: int
    strb: int
    resp: int
    latency: int     # cycles from the address handshake to R data / B response
    overlap: bool    # the other direction had a transaction in flight


class AxiSlaveAgent(uvm_component):

    def build_phase(self):
        self.ap = uvm_analysis_port("ap", self)
        self.mem = None
        self.state = None
        self.stall_pct = 0
        self.rng = random.Random(1)
        self.errors = []
        self.reset_regs()

    def start_program(self, mem, state, stall_pct, seed):
        self.mem, self.state = mem, state
        self.stall_pct = stall_pct
        self.rng = random.Random(seed)
        self.errors = []
        self.reset_regs()

    def reset_regs(self):
        self.arready = self.rvalid = self.ar_busy = 0
        self.rdata = self.rresp = self.ar_addr = 0
        self.awready = self.wready = self.bvalid = 0
        self.bresp = self.aw_got = self.w_got = 0
        self.aw_addr = self.w_data = self.w_strb = 0
        self.ar_cycle = self.aw_cycle = 0
        self.ar_overlap = self.aw_overlap = False
        self.cycle = 0

    def hold(self):
        return self.stall_pct and self.rng.random() * 100 < self.stall_pct

    def error(self, msg):
        if len(self.errors) < 5:
            self.errors.append(f"cycle {self.cycle}: {msg}")
        if self.state:
            self.state.fail(f"AXI: {msg}")

    async def run_phase(self):
        d = cocotb.top
        sig_in = (d.rst_n, d.m_arvalid, d.m_araddr, d.m_rready, d.m_awvalid, d.m_awaddr,
                  d.m_wvalid, d.m_wdata, d.m_wstrb, d.m_bready)
        sig_out = (d.m_arready, d.m_rvalid, d.m_rdata, d.m_rresp,
                   d.m_awready, d.m_wready, d.m_bvalid, d.m_bresp)
        driven = None
        prev = None
        while True:
            await FallingEdge(d.clk)
            cur = tuple(int(s.value) for s in sig_in)
            if prev is not None:
                self.step(prev, cur)
            prev = cur
            out = (self.arready, self.rvalid, self.rdata, self.rresp,
                   self.awready, self.wready, self.bvalid, self.bresp)
            if out != driven:
                for s, v in zip(sig_out, out):
                    s.value = v
                driven = out

    def step(self, p, c):
        """One rising edge: p = master outputs before it, c = after it."""
        rst, arvalid, araddr, rready, awvalid, awaddr, wvalid, wdata, wstrb, bready = p
        if not rst:
            self.reset_regs()
            return
        self.cycle += 1
        cyc = self.cycle
        mem = self.mem

        # master rules: a valid not taken at this edge must still be there,
        # with the same payload, after it
        if c[0]:
            if arvalid and not self.arready and (not c[1] or c[2] != araddr):
                self.error("ARVALID dropped or ARADDR changed before ARREADY")
            if awvalid and not self.awready and (not c[4] or c[5] != awaddr):
                self.error("AWVALID dropped or AWADDR changed before AWREADY")
            if wvalid and not self.wready and (not c[6] or c[7] != wdata or c[8] != wstrb):
                self.error("WVALID dropped or WDATA/WSTRB changed before WREADY")

        writing = self.aw_got or self.w_got or self.bvalid or awvalid or wvalid
        reading = self.ar_busy or self.rvalid or arvalid

        # read channel (all decisions from the values before the edge)
        arready, rvalid, ar_busy = self.arready, self.rvalid, self.ar_busy
        if arvalid and arready:
            self.ar_busy, self.ar_addr, self.arready, self.ar_cycle = 1, araddr, 0, cyc
            self.ar_overlap = writing
        elif not ar_busy and not rvalid:
            self.arready = 0 if self.hold() else 1
        if rvalid and rready:
            self.rvalid = 0
            self.ap.write(AxiTxn("read", self.ar_addr, self.rdata, 0xF, self.rresp,
                                 cyc - self.ar_cycle, self.ar_overlap))
        if ar_busy and not rvalid and not self.hold():
            self.rvalid, self.ar_busy = 1, 0
            ok = mem.mapped_read(self.ar_addr)
            self.rdata = mem.read(self.ar_addr) if ok else 0
            self.rresp = OKAY if ok else DECERR

        # write channels
        awready, wready, bvalid, aw_got, w_got = (self.awready, self.wready, self.bvalid,
                                                  self.aw_got, self.w_got)
        if awvalid and awready:
            self.aw_got, self.aw_addr, self.awready, self.aw_cycle = 1, awaddr, 0, cyc
            self.aw_overlap = reading
        elif not aw_got and not bvalid:
            self.awready = 0 if self.hold() else 1
        if wvalid and wready:
            self.w_got, self.w_data, self.w_strb, self.wready = 1, wdata, wstrb, 0
        elif not w_got and not bvalid:
            self.wready = 0 if self.hold() else 1
        if bvalid and bready:
            self.bvalid = 0
            self.ap.write(AxiTxn("write", self.aw_addr, self.w_data, self.w_strb, self.bresp,
                                 cyc - self.aw_cycle, self.aw_overlap))
        if aw_got and w_got and not bvalid and not self.hold():
            ok = mem.mapped_write(self.aw_addr)
            mem.write(self.aw_addr, self.w_data, self.w_strb)
            if self.state and self.aw_addr == self.state.tohost_word and self.w_data != 0:
                self.state.bus_tohost_done()
            self.bvalid, self.bresp = 1, (OKAY if ok else DECERR)
            self.aw_got = self.w_got = 0
