# load_use.S - late results (loads, CSR reads) followed directly by a user.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  la s0, tdat

  # Load-use into the ALU (one stall)
  TEST_CASE(2, x2, 0x22, lw x1, 4(s0); add x2, x1, x1)

  # Load-use, user one instruction later (no stall, MEM/WB forward)
  TEST_CASE(3, x2, 0x22, lw x1, 4(s0); nop; add x2, x1, x1)

  # Load feeding store data
  TEST_CASE(4, x2, 0x11, lw x1, 4(s0); sw x1, 16(s0); lw x2, 16(s0))

  # Load feeding a branch on the loaded value (not taken, then taken)
  TEST_CASE(5, x2, 1,    li x2, 0; lw x1, 4(s0); beq x1, x0, fail; addi x2, x0, 1)
  TEST_CASE(6, x2, 2,    li x2, 0; lw x1, 0(s0); beq x1, x0, 1f; j fail; 1: addi x2, x0, 2)

  # Load feeding a JALR target
  TEST_CASE(7, x2, 3,    li x2, 0; lw x1, 12(s0); jalr x0, 0(x1); j fail; .global ret7; ret7: addi x2, x0, 3)

  # Pointer chase: the loaded value is the next address
  TEST_CASE(8, x2, 0x11, lw x1, 8(s0); lw x2, 0(x1))

  # Sign and zero extension feeding the next instruction
  TEST_CASE(9,  x2, -2,  lb x1, 20(s0); add x2, x1, x0)
  TEST_CASE(10, x2, 0xFE, lbu x1, 20(s0); add x2, x1, x0)
  TEST_CASE(11, x2, -2,  lh x1, 20(s0); add x2, x1, x0)

  # A load into x0 is not a hazard and does not write
  TEST_CASE(12, x2, 0,   lw x0, 4(s0); add x2, x0, x0)

  # Both operands from loads, the second one load-use
  TEST_CASE(13, x2, 0x33, lw x1, 4(s0); lw x4, 24(s0); add x2, x1, x4)

  # CSR read used directly (CSR results are late, like loads)
  TEST_CASE(14, x2, 0x1234, li x1, 0x1234; csrw mscratch, x1; csrr x4, mscratch; add x2, x4, x0)
  TEST_CASE(15, x2, 0xA5,  li x1, 0x5A; csrw mscratch, x1; li x1, 0xA5; csrrw x4, mscratch, x1; csrr x2, mscratch)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat:
  .word 0          # 0
  .word 0x11       # 4
  .word tdat + 4   # 8:  pointer
  .word ret7       # 12: jump target
  .word 0          # 16: store slot
  .word 0xFFFFFFFE # 20: -2
  .word 0x22       # 24
RVTEST_DATA_END
