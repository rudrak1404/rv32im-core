# late_addr.S - late results (load, MUL, DIV, CSR read) used as an address:
# load address, store address and JALR target, by the next instruction and
# by the one after it. Random programs rarely compute addresses this way
# (coverage hole rv.haz in week 5), but each is its own forwarding or stall
# path. Also: MUL* with INT_MIN x -1, and WFI (a no-op on this core).
#
# s0 = data base. x1 = the address to produce, x6 = 1 (identity operand).

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  la s0, tdat
  li x6, 1
  addi x1, s0, 4                       # x1 = &tdat[1] (holds 0x11)
  csrw mscratch, x1

  # ---- load address -------------------------------------------------------
  TEST_CASE(2,  x2, 0x11, lw x3, 8(s0); lw x2, 0(x3))                 # load -> load addr, d1
  TEST_CASE(3,  x2, 0x11, lw x3, 8(s0); nop; lw x2, 0(x3))            # load -> load addr, d2
  TEST_CASE(4,  x2, 0x11, mul x3, x1, x6; lw x2, 0(x3))               # mul -> load addr, d1
  TEST_CASE(5,  x2, 0x11, mul x3, x1, x6; nop; lw x2, 0(x3))          # mul -> load addr, d2
  TEST_CASE(6,  x2, 0x11, divu x3, x1, x6; lw x2, 0(x3))              # div -> load addr, d1
  TEST_CASE(7,  x2, 0x11, divu x3, x1, x6; nop; lw x2, 0(x3))         # div -> load addr, d2
  TEST_CASE(8,  x2, 0x11, csrr x3, mscratch; lw x2, 0(x3))            # csr -> load addr, d1
  TEST_CASE(9,  x2, 0x11, csrr x3, mscratch; nop; lw x2, 0(x3))       # csr -> load addr, d2

  # ---- store address (stores to tdat[4], read back through s0) -------------
  TEST_CASE(10, x2, 10, li x5, 10; lw x3, 8(s0); sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(11, x2, 11, li x5, 11; lw x3, 8(s0); nop; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(12, x2, 12, li x5, 12; mul x3, x1, x6; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(13, x2, 13, li x5, 13; mul x3, x1, x6; nop; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(14, x2, 14, li x5, 14; divu x3, x1, x6; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(15, x2, 15, li x5, 15; divu x3, x1, x6; nop; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(16, x2, 16, li x5, 16; csrr x3, mscratch; sw x5, 12(x3); lw x2, 16(s0))
  TEST_CASE(17, x2, 17, li x5, 17; csrr x3, mscratch; nop; sw x5, 12(x3); lw x2, 16(s0))

  # ---- JALR target (x4 = the target; the producer moves it into x3) -------
  TEST_CASE(18, x2, 18, li x2, 0; la x4, 1f; sw x4, 20(s0); lw x3, 20(s0); jalr x0, 0(x3); j fail; 1: li x2, 18)
  TEST_CASE(19, x2, 19, li x2, 0; la x4, 1f; sw x4, 20(s0); lw x3, 20(s0); nop; jalr x0, 0(x3); j fail; 1: li x2, 19)
  TEST_CASE(20, x2, 20, li x2, 0; la x4, 1f; mul x3, x4, x6; jalr x0, 0(x3); j fail; 1: li x2, 20)
  TEST_CASE(21, x2, 21, li x2, 0; la x4, 1f; mul x3, x4, x6; nop; jalr x0, 0(x3); j fail; 1: li x2, 21)
  TEST_CASE(22, x2, 22, li x2, 0; la x4, 1f; divu x3, x4, x6; jalr x0, 0(x3); j fail; 1: li x2, 22)
  TEST_CASE(23, x2, 23, li x2, 0; la x4, 1f; divu x3, x4, x6; nop; jalr x0, 0(x3); j fail; 1: li x2, 23)
  TEST_CASE(24, x2, 24, li x2, 0; la x4, 1f; csrw mscratch, x4; csrr x3, mscratch; jalr x0, 0(x3); j fail; 1: li x2, 24)
  TEST_CASE(25, x2, 25, li x2, 0; la x4, 1f; csrw mscratch, x4; csrr x3, mscratch; nop; jalr x0, 0(x3); j fail; 1: li x2, 25)

  # ---- MUL family on INT_MIN x -1 (the 64-bit product is 2^31) -------------
  li x4, 0x80000000
  li x5, -1
  TEST_CASE(26, x2, 0x80000000, mul    x2, x4, x5)
  TEST_CASE(27, x2, 0x00000000, mulh   x2, x4, x5)
  TEST_CASE(28, x2, 0x80000000, mulhsu x2, x4, x5)
  TEST_CASE(29, x2, 0x7FFFFFFF, mulhu  x2, x4, x5)

  # ---- WFI is a no-op ------------------------------------------------------
  TEST_CASE(30, x2, 30, li x2, 0; wfi; li x2, 30)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat:
  .word 0          # 0
  .word 0x11       # 4
  .word tdat + 4   # 8:  pointer to tdat[1]
  .word 0          # 12
  .word 0          # 16: store slot (x3 + 12 = tdat + 16)
  .word 0          # 20: jump-target slot
RVTEST_DATA_END
