# muldiv.S - multiply / divide hazards.
#
# MUL results are late (end of MEM): a direct user stalls one cycle.
# DIV holds EX for the divider latency; its result is forwarded from MEM.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  # Back-to-back dependent multiplies
  TEST_CASE(2, x4, 0x51, li x1, 3; li x2, 3; mul x3, x1, x2; mul x4, x3, x3)

  # Back-to-back independent multiplies (fully pipelined)
  TEST_CASE(3, x5, 26, li x1, 2; li x2, 3; mul x3, x1, x2; mul x4, x2, x2; add x5, x3, x4; add x5, x5, x4; add x5, x5, x1)

  # Multiply result used one and two instructions later
  TEST_CASE(4, x4, 12, li x1, 6; li x2, 2; mul x3, x1, x2; nop; add x4, x3, x0)
  TEST_CASE(5, x4, 12, li x1, 6; li x2, 2; mul x3, x1, x2; nop; nop; add x4, x3, x0)

  # Multiply result as store data and as a load address offset base
  TEST_CASE(6, x4, 42, la x6, tdat; li x1, 6; li x2, 7; mul x3, x1, x2; sw x3, 0(x6); lw x4, 0(x6))

  # MULH family directly after a load (load-use into the multiplier)
  TEST_CASE(7, x3, -1, la x6, tdat; li x1, -1; sw x1, 4(x6); lw x2, 4(x6); mulh x3, x2, x2; addi x3, x3, -1)

  # Divide followed by a dependent instruction (forward from MEM)
  TEST_CASE(8, x4, 28, li x1, 100; li x2, 7; div x3, x1, x2; add x4, x3, x3)

  # Divide whose operand comes from a load (load-use stall, then divide)
  TEST_CASE(9, x3, 5, la x6, tdat; li x1, 35; sw x1, 8(x6); lw x2, 8(x6); li x5, 7; divu x3, x2, x5)
  TEST_CASE(10, x3, 5, la x6, tdat; li x5, 7; lw x2, 8(x6); divu x3, x2, x5)

  # Dependent divides back to back
  TEST_CASE(11, x4, 2, li x1, 1000; li x2, 10; div x3, x1, x2; div x4, x3, x2; div x4, x4, x2; slli x4, x4, 1)

  # Divide then multiply then divide, all dependent
  TEST_CASE(12, x5, 4, li x1, 64; li x2, 4; divu x3, x1, x2; mul x4, x3, x2; remu x5, x4, x3; addi x5, x5, 4)

  # Remainder special cases through the pipeline
  TEST_CASE(13, x3, 17,  li x1, 17; li x2, 0; rem x3, x1, x2)
  TEST_CASE(14, x3, -1,  li x1, 17; li x2, 0; div x3, x1, x2)
  TEST_CASE(15, x3, 0,   li x1, 0x80000000; li x2, -1; rem x3, x1, x2)

  # An older instruction's result is still visible to a divide that waited
  TEST_CASE(16, x4, 3, li x1, 9; li x2, 3; addi x7, x0, 0; div x3, x1, x2; div x4, x1, x3)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat: .word 0, 0, 0, 0
RVTEST_DATA_END
