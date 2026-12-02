"""RV32IM + Zicsr + Zifencei decoding for the coverage model.

decode(word) gives the mnemonic, an instruction class and the fields the
coverage model samples. Anything that is not a legal instruction for this
core decodes as "illegal".
"""
from dataclasses import dataclass

R_ALU = {(0x00, 0): "add", (0x20, 0): "sub", (0x00, 1): "sll", (0x00, 2): "slt",
         (0x00, 3): "sltu", (0x00, 4): "xor", (0x00, 5): "srl", (0x20, 5): "sra",
         (0x00, 6): "or", (0x00, 7): "and"}
M_OPS = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
I_ALU = {0: "addi", 2: "slti", 3: "sltiu", 4: "xori", 6: "ori", 7: "andi"}
BRANCH = {0: "beq", 1: "bne", 4: "blt", 5: "bge", 6: "bltu", 7: "bgeu"}
LOAD = {0: "lb", 1: "lh", 2: "lw", 4: "lbu", 5: "lhu"}
STORE = {0: "sb", 1: "sh", 2: "sw"}
CSR_OPS = {1: "csrrw", 2: "csrrs", 3: "csrrc", 5: "csrrwi", 6: "csrrsi", 7: "csrrci"}

ALL_MNEMONICS = (["lui", "auipc", "jal", "jalr"] + list(BRANCH.values()) + list(LOAD.values())
                 + list(STORE.values()) + list(I_ALU.values()) + ["slli", "srli", "srai"]
                 + list(R_ALU.values()) + M_OPS + list(CSR_OPS.values())
                 + ["fence", "fence.i", "ecall", "ebreak", "mret", "wfi"])

# access size in bytes for loads and stores
SIZE = {"lb": 1, "lbu": 1, "sb": 1, "lh": 2, "lhu": 2, "sh": 2, "lw": 4, "sw": 4}


@dataclass
class Insn:
    mnemonic: str
    cls: str           # alu_r, alu_i, shift_i, muldiv, branch, jump, load, store,
                       # upper, csr, system, fence, illegal
    rd: int = 0
    rs1: int = 0
    rs2: int = 0
    imm: int = 0
    csr: int = 0
    reads_rs1: bool = False
    reads_rs2: bool = False
    writes_rd: bool = False


def sext(v, bits):
    return v - (1 << bits) if v & (1 << (bits - 1)) else v


def decode(w: int) -> Insn:
    op = w & 0x7F
    rd = (w >> 7) & 0x1F
    f3 = (w >> 12) & 0x7
    rs1 = (w >> 15) & 0x1F
    rs2 = (w >> 20) & 0x1F
    f7 = w >> 25
    imm_i = sext(w >> 20, 12)
    bad = Insn("illegal", "illegal")
    if w & 3 != 3:
        return bad

    if op == 0x37 or op == 0x17:
        return Insn("lui" if op == 0x37 else "auipc", "upper", rd=rd, imm=w & 0xFFFFF000,
                    writes_rd=True)
    if op == 0x6F:
        imm = sext(((w >> 31) << 20) | (((w >> 12) & 0xFF) << 12) | (((w >> 20) & 1) << 11)
                   | (((w >> 21) & 0x3FF) << 1), 21)
        return Insn("jal", "jump", rd=rd, imm=imm, writes_rd=True)
    if op == 0x67 and f3 == 0:
        return Insn("jalr", "jump", rd=rd, rs1=rs1, imm=imm_i, reads_rs1=True, writes_rd=True)
    if op == 0x63 and f3 in BRANCH:
        imm = sext(((w >> 31) << 12) | (((w >> 7) & 1) << 11) | (((w >> 25) & 0x3F) << 5)
                   | (((w >> 8) & 0xF) << 1), 13)
        return Insn(BRANCH[f3], "branch", rs1=rs1, rs2=rs2, imm=imm,
                    reads_rs1=True, reads_rs2=True)
    if op == 0x03 and f3 in LOAD:
        return Insn(LOAD[f3], "load", rd=rd, rs1=rs1, imm=imm_i, reads_rs1=True, writes_rd=True)
    if op == 0x23 and f3 in STORE:
        imm = sext(((w >> 25) << 5) | ((w >> 7) & 0x1F), 12)
        return Insn(STORE[f3], "store", rs1=rs1, rs2=rs2, imm=imm,
                    reads_rs1=True, reads_rs2=True)
    if op == 0x13:
        if f3 in I_ALU:
            return Insn(I_ALU[f3], "alu_i", rd=rd, rs1=rs1, imm=imm_i,
                        reads_rs1=True, writes_rd=True)
        if f3 == 1 and f7 == 0:
            return Insn("slli", "shift_i", rd=rd, rs1=rs1, imm=rs2, reads_rs1=True, writes_rd=True)
        if f3 == 5 and f7 in (0, 0x20):
            return Insn("srli" if f7 == 0 else "srai", "shift_i", rd=rd, rs1=rs1, imm=rs2,
                        reads_rs1=True, writes_rd=True)
        return bad
    if op == 0x33:
        if f7 == 1:
            return Insn(M_OPS[f3], "muldiv", rd=rd, rs1=rs1, rs2=rs2,
                        reads_rs1=True, reads_rs2=True, writes_rd=True)
        if (f7, f3) in R_ALU:
            return Insn(R_ALU[(f7, f3)], "alu_r", rd=rd, rs1=rs1, rs2=rs2,
                        reads_rs1=True, reads_rs2=True, writes_rd=True)
        return bad
    if op == 0x0F:
        if f3 == 0:
            return Insn("fence", "fence")
        if f3 == 1:
            return Insn("fence.i", "fence")
        return bad
    if op == 0x73:
        if f3 in CSR_OPS:
            reg = f3 < 4
            return Insn(CSR_OPS[f3], "csr", rd=rd, rs1=rs1, csr=w >> 20,
                        reads_rs1=reg, writes_rd=True)
        if f3 == 0 and rd == 0 and rs1 == 0:
            name = {0x000: "ecall", 0x001: "ebreak", 0x302: "mret", 0x105: "wfi"}.get(w >> 20)
            if name:
                return Insn(name, "system")
        return bad
    return bad
