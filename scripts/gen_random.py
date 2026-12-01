#!/usr/bin/env python3
"""Constrained-random RV32IM test programs for lockstep comparison with Spike.

Each seed gives one self-contained assembly program in the riscv-tests "p"
environment. The program is not self-checking: it is run on the core and on
Spike, and the two retire traces are compared instruction by instruction.

Bias, to stress the pipeline rather than the ALU alone:
  - a small register pool per program, so most instructions depend on the
    previous one or two (forwarding, load-use, late MUL/CSR results);
  - registers seeded with corner values (0, -1, INT_MIN, INT_MAX, ...);
  - loads and stores to a 2 KB buffer, a few misaligned on purpose (trap);
  - forward branches and jumps, bounded backward loops, JALR through a
    register just written, FENCE.I;
  - MUL/DIV with corner operands (x/0, INT_MIN/-1);
  - CSR traffic on mscratch and reads of trap CSRs;
  - EBREAK and illegal encodings; the handler skips the faulting instruction.

Not generated: reads of mcycle/minstret/cycle/instret, mip and the
implementation-defined ID CSRs (their values legitimately differ from Spike,
and a different value would spread to later instructions), ECALL (ends the
test in this environment), writes to mtvec/mepc/mstatus (would break the
handler).

Reserved registers: x29 = data buffer base, x30/x31 (t5/t6) are clobbered by
the environment's trap vector, x28 = loop counter.

Usage: gen_random.py <seed> <out.S>
"""
import random
import sys

CORNERS = [0, 1, 2, -1, -2, 0x7FFFFFFF, -0x80000000, 0x80000001 - (1 << 32),
           0x0000FFFF, 0xFFFF, 0x55555555, -0x55555556, 31, 32, 33]

R_ALU = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_ALU = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SHIFT_I = ["slli", "srli", "srai"]
MULDIV = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
LOADS = [("lb", 1), ("lh", 2), ("lw", 4), ("lbu", 1), ("lhu", 2)]
STORES = [("sb", 1), ("sh", 2), ("sw", 4)]
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
# Only CSRs whose value is defined by the ISA and this program. Left out:
# mip (Spike's platform timer sets MTIP; this core's system has no timer) and
# mvendorid / marchid / mimpid (implementation-defined: Spike's marchid is 5).
CSR_READ = ["mscratch", "mstatus", "misa", "mepc", "mcause", "mtval", "mtvec", "mie",
            "mhartid", "mcountinhibit"]
ILLEGAL = [0x00000000, 0xFFFFFFFF, 0x0000707F, 0x3020007F, 0x7C001073, 0x00005033]

BUF_BYTES = 2048


class Gen:
    def __init__(self, seed: int):
        self.r = random.Random(seed)
        self.lines = []
        self.label = 0
        size = self.r.choice([3, 4, 5, 6, 8, 12, 27])
        self.pool = self.r.sample(range(1, 28), size)

    def reg(self):
        return f"x{self.r.choice(self.pool)}"

    def src(self):
        return "x0" if self.r.random() < 0.08 else self.reg()

    def new_label(self):
        self.label += 1
        return f"L{self.label}"

    def emit(self, s):
        self.lines.append("  " + s)

    def imm12(self):
        return self.r.choice([0, 1, -1, 2047, -2048, self.r.randint(-2048, 2047)])

    # ------------------------------------------------------------ instruction kinds
    def alu(self):
        if self.r.random() < 0.5:
            self.emit(f"{self.r.choice(R_ALU)} {self.reg()}, {self.src()}, {self.src()}")
        elif self.r.random() < 0.7:
            self.emit(f"{self.r.choice(I_ALU)} {self.reg()}, {self.src()}, {self.imm12()}")
        else:
            self.emit(f"{self.r.choice(SHIFT_I)} {self.reg()}, {self.src()}, {self.r.randint(0, 31)}")

    def upper(self):
        op = self.r.choice(["lui", "auipc"])
        self.emit(f"{op} {self.reg()}, {self.r.randint(0, 0xFFFFF)}")

    def muldiv(self):
        if self.r.random() < 0.2:      # make a corner operand right before
            self.emit(f"li {self.reg()}, {self.r.choice(CORNERS)}")
        self.emit(f"{self.r.choice(MULDIV)} {self.reg()}, {self.src()}, {self.src()}")

    def offset(self, size, misaligned=False):
        off = self.r.randrange(-BUF_BYTES // 2, BUF_BYTES // 2 - 4, size)
        if misaligned and size > 1:
            off += self.r.randint(1, size - 1)
        return off

    def load(self):
        op, size = self.r.choice(LOADS)
        self.emit(f"{op} {self.reg()}, {self.offset(size, self.r.random() < 0.04)}(x29)")

    def store(self):
        op, size = self.r.choice(STORES)
        self.emit(f"{op} {self.src()}, {self.offset(size, self.r.random() < 0.04)}(x29)")

    def branch(self):
        lab = self.new_label()
        self.emit(f"{self.r.choice(BRANCHES)} {self.src()}, {self.src()}, {lab}")
        for _ in range(self.r.randint(0, 3)):
            self.simple()
        self.lines.append(f"{lab}:")

    def loop(self):
        lab = self.new_label()
        self.emit(f"li x28, {self.r.randint(1, 5)}")
        self.lines.append(f"{lab}:")
        for _ in range(self.r.randint(1, 4)):
            self.simple()
        self.emit("addi x28, x28, -1")
        self.emit(f"bnez x28, {lab}")

    def jump(self):
        lab = self.new_label()
        if self.r.random() < 0.5:
            self.emit(f"jal {self.src() if self.r.random() < 0.2 else self.reg()}, {lab}")
        else:
            t = self.reg()
            self.emit(f"la {t}, {lab}")
            self.emit(f"jalr {self.reg()}, 0({t})")
        for _ in range(self.r.randint(0, 2)):
            self.simple()
        self.lines.append(f"{lab}:")

    def csr(self):
        k = self.r.random()
        if k < 0.5:
            op = self.r.choice(["csrrw", "csrrs", "csrrc"])
            self.emit(f"{op} {self.reg()}, mscratch, {self.src()}")
        elif k < 0.7:
            op = self.r.choice(["csrrwi", "csrrsi", "csrrci"])
            self.emit(f"{op} {self.reg()}, mscratch, {self.r.randint(0, 31)}")
        else:
            self.emit(f"csrr {self.reg()}, {self.r.choice(CSR_READ)}")

    def fault(self):
        k = self.r.random()
        if k < 0.4:
            self.emit("ebreak")
        else:
            self.emit(f".word 0x{self.r.choice(ILLEGAL):08x}")

    def simple(self):
        """An instruction that does not change control flow."""
        k = self.r.random()
        if k < 0.40:
            self.alu()
        elif k < 0.55:
            self.load()
        elif k < 0.68:
            self.store()
        elif k < 0.83:
            self.muldiv()
        elif k < 0.88:
            self.upper()
        elif k < 0.95:
            self.csr()
        else:
            self.emit("nop")

    def body(self, n):
        while len(self.lines) < n:
            k = self.r.random()
            if k < 0.70:
                self.simple()
            elif k < 0.80:
                self.branch()
            elif k < 0.85:
                self.jump()
            elif k < 0.89:
                self.loop()
            elif k < 0.92:
                self.emit(self.r.choice(["fence", "fence.i"]))
            elif k < 0.95:
                self.fault()
            else:
                self.simple()

    def program(self):
        out = ['#include "riscv_test.h"', '#include "test_macros.h"', "",
               "RVTEST_RV32M", "RVTEST_CODE_BEGIN", "",
               f"  la x29, buf + {BUF_BYTES // 2}"]
        for x in self.pool:
            out.append(f"  li x{x}, {self.r.choice(CORNERS + [self.r.randint(-2**31, 2**31 - 1)])}")
        self.body(self.r.randint(60, 400))
        out += self.lines
        out += ["", "  RVTEST_PASS", "  TEST_PASSFAIL", "",
                "  .align 2",
                "mtvec_handler:",
                "  csrr t5, mepc",
                "  addi t5, t5, 4",
                "  csrw mepc, t5",
                "  mret", "",
                "RVTEST_CODE_END", "", "  .data", "RVTEST_DATA_BEGIN", "  TEST_DATA",
                "  .align 4", "buf:"]
        for _ in range(BUF_BYTES // 4):
            out.append(f"  .word 0x{self.r.getrandbits(32):08x}")
        out += ["RVTEST_DATA_END", ""]
        return "\n".join(out)


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    with open(sys.argv[2], "w", newline="\n") as f:
        f.write(Gen(int(sys.argv[1])).program())
    return 0


if __name__ == "__main__":
    sys.exit(main())
