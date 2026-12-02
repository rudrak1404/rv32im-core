"""Functional coverage model (cocotb-coverage), the week-5 closure target.

Groups (docs/verification_plan.md, Layer 9, lists every bin and waiver):

  rv.insn     every instruction; every register as rd, rs1 and rs2
  rv.alu      ALU op x class of operand a x class of operand b (zero/pos/neg)
  rv.md       MUL/DIV op x a (zero/pos/neg/INT_MIN) x b (zero/pos/neg/-1)
  rv.br       branch x taken x direction; jumps with and without a link
  rv.mem      load/store x byte offset; access regions
  rv.trap     each exception cause, each kind of illegal instruction, each
              misaligned access
  rv.csr      each CSR group x read / write
  rv.haz      read-after-write: producer x consumer x distance (1 or 2)
  rv.uarch    pipeline, predictor and cache events, and a few combinations
  rv.axi      read and write latency, reads and writes in flight together,
              error responses

Instruction-level groups are sampled per retired instruction (RVFI); the
event groups once per distinct cov_ev pattern per program; AXI per
completed transaction.
"""
from collections import deque

from cocotb_coverage.coverage import CoverCross, CoverPoint, coverage_section
from pyuvm import uvm_subscriber

from .isa import ALL_MNEMONICS, BRANCH, I_ALU, M_OPS, R_ALU, SIZE, decode
from . import monitors as M

ALU_OPS = list(R_ALU.values()) + list(I_ALU.values()) + ["slli", "srli", "srai"]
SHIFT_I = ["slli", "srli", "srai"]
MEM_OPS = ["lb", "lh", "lw", "lbu", "lhu", "sb", "sh", "sw"]
MISALIGNED = [(op, off) for op in MEM_OPS for off in range(4) if off % SIZE[op]]
PRODUCERS = ["alu", "load", "mul", "div", "csr"]
CONSUMERS = ["alu", "branch", "load_addr", "store_addr", "store_data", "jalr"]
TRAPS = ["inst_misaligned", "illegal", "breakpoint", "load_misaligned", "store_misaligned",
         "ecall"]
ILLEGAL_KINDS = ["decode", "csr_missing", "csr_readonly_write"]
CSR_GROUPS = ["mstatus", "misa", "mie", "mtvec", "mstatush", "mcountinhibit", "mscratch",
              "mepc", "mcause", "mtval", "mip", "mcounter", "ucounter", "mhpmcounter",
              "mhpmevent", "id", "unimplemented"]
EVENTS = {"freeze": M.EV_FREEZE, "load_use": M.EV_LOAD_USE, "div_stall": M.EV_DIV_STALL,
          "mispredict": M.EV_MISPREDICT, "trap_redirect": M.EV_TRAP_REDIRECT,
          "fence_i": M.EV_FENCE_I, "fwd_m1": M.EV_FWD_M1, "fwd_m2": M.EV_FWD_M2,
          "fwd_w1": M.EV_FWD_W1, "fwd_w2": M.EV_FWD_W2, "ic_miss": M.EV_IC_MISS,
          "dc_ld_hit": M.EV_DC_LD_HIT, "dc_ld_miss": M.EV_DC_LD_MISS,
          "dc_ld_unc": M.EV_DC_LD_UNC, "dc_st_go": M.EV_DC_ST_GO,
          "dc_st_block": M.EV_DC_ST_BLOCK}
COMBOS = {"freeze+load_use": ("freeze", "load_use"), "freeze+div_stall": ("freeze", "div_stall"),
          "fwd_m1+fwd_m2": ("fwd_m1", "fwd_m2"), "fwd_w1+fwd_w2": ("fwd_w1", "fwd_w2"),
          "fwd_m1+fwd_w2": ("fwd_m1", "fwd_w2"), "fwd_w1+fwd_m2": ("fwd_w1", "fwd_m2")}
# (conditional branch, taken, predicted taken); jumps are always taken
BPRED = [(1, 0, 0), (1, 0, 1), (1, 1, 0), (1, 1, 1), (0, 1, 0), (0, 1, 1)]
LATENCY = ["<=2", "3-4", "5-8", "9+"]


def vclass(v):
    return "zero" if v == 0 else ("neg" if v >> 31 else "pos")


def md_a(v):
    return "min" if v == 0x80000000 else vclass(v)


def md_b(v):
    return "m1" if v == 0xFFFFFFFF else vclass(v)


def csr_group(a):
    named = {0x300: "mstatus", 0x301: "misa", 0x304: "mie", 0x305: "mtvec", 0x310: "mstatush",
             0x320: "mcountinhibit", 0x340: "mscratch", 0x341: "mepc", 0x342: "mcause",
             0x343: "mtval", 0x344: "mip"}
    if a in named:
        return named[a]
    if a in (0xB00, 0xB02, 0xB80, 0xB82):
        return "mcounter"
    if a in (0xC00, 0xC02, 0xC80, 0xC82):
        return "ucounter"
    if 0xB03 <= a <= 0xB1F or 0xB83 <= a <= 0xB9F:
        return "mhpmcounter"
    if 0x323 <= a <= 0x33F:
        return "mhpmevent"
    if 0xF11 <= a <= 0xF15:
        return "id"
    return "unimplemented"


def latency(n):
    return "<=2" if n <= 2 else "3-4" if n <= 4 else "5-8" if n <= 8 else "9+"


class S:
    """The values one sampling call looks at."""


# ------------------------------------------------------------------ sections
cov_insn = coverage_section(
    CoverPoint("rv.insn.mnemonic", xf=lambda s: s.mnem, bins=ALL_MNEMONICS),
    CoverPoint("rv.insn.rd", xf=lambda s: s.rd, bins=list(range(32))),
    CoverPoint("rv.insn.rs1", xf=lambda s: s.rs1, bins=list(range(32))),
    CoverPoint("rv.insn.rs2", xf=lambda s: s.rs2, bins=list(range(32))),
)

cov_alu = coverage_section(
    CoverPoint("rv.alu.op", xf=lambda s: s.mnem, bins=ALU_OPS),
    CoverPoint("rv.alu.a", xf=lambda s: s.a, bins=["zero", "pos", "neg"]),
    CoverPoint("rv.alu.b", xf=lambda s: s.b, bins=["zero", "pos", "neg"]),
    CoverCross("rv.alu.op_x_a_x_b", items=["rv.alu.op", "rv.alu.a", "rv.alu.b"],
               ign_bins=[(op, None, "neg") for op in SHIFT_I]),
)

cov_md = coverage_section(
    CoverPoint("rv.md.op", xf=lambda s: s.mnem, bins=M_OPS),
    CoverPoint("rv.md.a", xf=lambda s: s.a, bins=["zero", "pos", "neg", "min"]),
    CoverPoint("rv.md.b", xf=lambda s: s.b, bins=["zero", "pos", "neg", "m1"]),
    CoverCross("rv.md.op_x_a_x_b", items=["rv.md.op", "rv.md.a", "rv.md.b"]),
)

cov_br = coverage_section(
    CoverPoint("rv.br.op", xf=lambda s: s.mnem, bins=list(BRANCH.values())),
    CoverPoint("rv.br.taken", xf=lambda s: s.taken, bins=[True, False]),
    CoverPoint("rv.br.dir", xf=lambda s: s.dir, bins=["fwd", "back"]),
    CoverCross("rv.br.op_x_taken_x_dir", items=["rv.br.op", "rv.br.taken", "rv.br.dir"]),
)

cov_jump = coverage_section(
    CoverPoint("rv.br.jump", xf=lambda s: (s.mnem, s.link),
               bins=[("jal", True), ("jal", False), ("jalr", True), ("jalr", False)]),
)

cov_mem = coverage_section(
    CoverPoint("rv.mem.op", xf=lambda s: s.mnem, bins=MEM_OPS),
    CoverPoint("rv.mem.offset", xf=lambda s: s.offset, bins=[0, 1, 2, 3]),
    CoverCross("rv.mem.op_x_offset", items=["rv.mem.op", "rv.mem.offset"], ign_bins=MISALIGNED),
    CoverPoint("rv.mem.region", xf=lambda s: s.region,
               bins=["load_ram", "load_scratch", "store_ram", "store_scratch", "store_console"]),
)

cov_trap = coverage_section(
    CoverPoint("rv.trap.cause", xf=lambda s: s.cause, bins=TRAPS),
    CoverPoint("rv.trap.illegal", xf=lambda s: s.illegal, bins=ILLEGAL_KINDS),
    CoverPoint("rv.trap.misaligned", xf=lambda s: s.misaligned, bins=MISALIGNED),
)

cov_csr = coverage_section(
    CoverPoint("rv.csr.reg", xf=lambda s: s.group, bins=CSR_GROUPS),
    CoverPoint("rv.csr.access", xf=lambda s: s.access, bins=["read", "write"]),
    CoverCross("rv.csr.reg_x_access", items=["rv.csr.reg", "rv.csr.access"]),
)

cov_haz = coverage_section(
    CoverPoint("rv.haz.producer", xf=lambda s: s.producer, bins=PRODUCERS),
    CoverPoint("rv.haz.consumer", xf=lambda s: s.consumer, bins=CONSUMERS),
    CoverPoint("rv.haz.dist", xf=lambda s: s.dist, bins=[1, 2]),
    CoverCross("rv.haz.producer_x_consumer_x_dist",
               items=["rv.haz.producer", "rv.haz.consumer", "rv.haz.dist"]),
)

cov_uarch = coverage_section(
    CoverPoint("rv.uarch.event", xf=lambda s: s.active, rel=lambda val, b: b in val,
               bins=list(EVENTS), inj=False),
    CoverPoint("rv.uarch.combo", xf=lambda s: s.active,
               rel=lambda val, b: all(e in val for e in COMBOS[b]), bins=list(COMBOS), inj=False),
    CoverPoint("rv.uarch.wb_count", xf=lambda s: s.wb, bins=[0, 1, 2, 3, 4]),
    CoverPoint("rv.uarch.ld_miss_wb", xf=lambda s: s.wb if "dc_ld_miss" in s.active else None,
               bins=[0, 1, 2, 3, 4]),
    CoverPoint("rv.uarch.bpred", xf=lambda s: s.bp, bins=BPRED),
)

cov_axi = coverage_section(
    CoverPoint("rv.axi.read_latency", xf=lambda s: s.rlat, bins=LATENCY),
    CoverPoint("rv.axi.write_latency", xf=lambda s: s.wlat, bins=LATENCY),
    CoverPoint("rv.axi.overlap", xf=lambda s: s.overlap,
               bins=["read_during_write", "write_during_read"]),
    CoverPoint("rv.axi.resp", xf=lambda s: s.resp,
               bins=[("read", "okay"), ("write", "okay"), ("read", "decerr"), ("write", "decerr")]),
)


@cov_insn
def sample_insn(s): pass
@cov_alu
def sample_alu(s): pass
@cov_md
def sample_md(s): pass
@cov_br
def sample_br(s): pass
@cov_jump
def sample_jump(s): pass
@cov_mem
def sample_mem(s): pass
@cov_trap
def sample_trap(s): pass
@cov_csr
def sample_csr(s): pass
@cov_haz
def sample_haz(s): pass
@cov_uarch
def sample_uarch(s): pass
@cov_axi
def sample_axi(s): pass


def producer_class(i):
    if i.cls in ("alu_r", "alu_i", "shift_i", "upper", "jump"):
        return "alu"
    if i.cls == "load":
        return "load"
    if i.cls == "muldiv":
        return "mul" if i.mnemonic.startswith("mul") else "div"
    if i.cls == "csr":
        return "csr"
    return None


def consumers(i):
    """(register, consumer class) for each source operand."""
    if i.cls == "branch":
        return [(i.rs1, "branch"), (i.rs2, "branch")]
    if i.cls == "load":
        return [(i.rs1, "load_addr")]
    if i.cls == "store":
        return [(i.rs1, "store_addr"), (i.rs2, "store_data")]
    if i.mnemonic == "jalr":
        return [(i.rs1, "jalr")]
    out = []
    if i.reads_rs1:
        out.append((i.rs1, "alu"))
    if i.reads_rs2:
        out.append((i.rs2, "alu"))
    return out


class IsaCoverage(uvm_subscriber):
    """Instruction-level coverage from the retire stream."""

    def build_phase(self):
        self.history = deque(maxlen=2)    # (rd, producer class) of the last retired

    def start_program(self):
        self.history.clear()

    def write(self, r):
        i = decode(r.insn)
        s = S()
        s.mnem = i.mnemonic if i.cls != "illegal" else None
        s.rd = i.rd if i.writes_rd else None
        s.rs1 = i.rs1 if i.reads_rs1 else None
        s.rs2 = i.rs2 if i.reads_rs2 else None
        sample_insn(s)
        a, b = r.rs1_rdata, r.rs2_rdata

        if r.trap:
            self.trap(r, i, s, a)
            self.history.clear()
            return

        if i.cls in ("alu_r", "alu_i", "shift_i"):
            s.a = vclass(a)
            s.b = vclass(b) if i.cls == "alu_r" else vclass(i.imm & 0xFFFFFFFF)
            sample_alu(s)
        elif i.cls == "muldiv":
            s.a, s.b = md_a(a), md_b(b)
            sample_md(s)
        elif i.cls == "branch":
            s.taken = r.pc_wdata != ((r.pc_rdata + 4) & 0xFFFFFFFF)
            s.dir = "back" if i.imm < 0 else "fwd"
            sample_br(s)
        elif i.cls == "jump":
            s.link = i.rd != 0
            sample_jump(s)
        elif i.cls in ("load", "store"):
            addr = (a + i.imm) & 0xFFFFFFFF
            s.offset = addr & 3
            kind = "load" if i.cls == "load" else "store"
            where = ("ram" if addr >= 0x80000000 else "scratch" if (addr & ~3) == 0x10000010
                     else "console" if (addr & ~3) == 0x10000000 else None)
            s.region = f"{kind}_{where}" if where else None
            sample_mem(s)
        elif i.cls == "csr":
            self.csr(i, s)

        for reg, cons in consumers(i):
            if reg == 0:
                continue
            for dist, (rd, prod) in enumerate(reversed(self.history), 1):
                if rd == reg:
                    if prod:
                        s.producer, s.consumer, s.dist = prod, cons, dist
                        sample_haz(s)
                    break
        self.history.append((i.rd if i.writes_rd else 0, producer_class(i)))

    def csr(self, i, s):
        s.group = csr_group(i.csr)
        writes = i.mnemonic in ("csrrw", "csrrwi") or i.rs1 != 0
        s.access = "write" if writes else "read"
        sample_csr(s)
        return s

    def trap(self, r, i, s, a):
        s.cause = s.illegal = s.misaligned = None
        if i.cls in ("load", "store"):
            off = (a + i.imm) & 3
            s.cause = "load_misaligned" if i.cls == "load" else "store_misaligned"
            s.misaligned = (i.mnemonic, off)
        elif i.cls in ("jump", "branch"):
            s.cause = "inst_misaligned"
        elif i.mnemonic == "ecall":
            s.cause = "ecall"
        elif i.mnemonic == "ebreak":
            s.cause = "breakpoint"
        else:
            s.cause = "illegal"
            if i.cls == "csr":
                self.csr(i, s)
                s.illegal = ("csr_missing" if s.group == "unimplemented" else
                             "csr_readonly_write")
            else:
                s.illegal = "decode"
        sample_trap(s)


def sample_events(events):
    """Once per distinct cov_ev pattern seen in a program."""
    for ev in events:
        s = S()
        s.active = {name for name, bit in EVENTS.items() if ev >> bit & 1}
        s.wb = ev >> M.EV_WB_SHIFT
        s.bp = ((ev >> M.EV_BP_IS_BR & 1, ev >> M.EV_BP_TAKEN & 1, ev >> M.EV_BP_PRED_TAKEN & 1)
                if ev >> M.EV_BP_UPD & 1 else None)
        sample_uarch(s)


class AxiCoverage(uvm_subscriber):

    def write(self, t):
        s = S()
        s.rlat = latency(t.latency) if t.kind == "read" else None
        s.wlat = latency(t.latency) if t.kind == "write" else None
        s.overlap = (("read_during_write" if t.kind == "read" else "write_during_read")
                     if t.overlap else None)
        s.resp = (t.kind, "okay" if t.resp == 0 else "decerr")
        sample_axi(s)
