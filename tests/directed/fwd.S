# fwd.S - forwarding paths into EX.
#
# Each case puts the producer at a fixed distance from the consumer, so one
# specific path is exercised: EX/MEM (distance 1), MEM/WB (distance 2) and the
# register-file write-first bypass (distance 3).

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  # EX/MEM -> EX, both operands
  TEST_CASE(2, x2, 10,  addi x1, x0, 5; add x2, x1, x1)

  # MEM/WB -> EX
  TEST_CASE(3, x2, 14,  addi x1, x0, 7; nop; add x2, x1, x1)

  # Register file write-first bypass (WB and ID in the same cycle)
  TEST_CASE(4, x2, 18,  addi x1, x0, 9; nop; nop; add x2, x1, x1)

  # Both stages hold x1: the newer value (EX/MEM) must win
  TEST_CASE(5, x2, 4,   addi x1, x0, 1; addi x1, x0, 2; add x2, x1, x1)

  # rs1 from MEM/WB and rs2 from EX/MEM at the same time
  TEST_CASE(6, x4, 7,   addi x1, x0, 3; addi x2, x0, 4; add x4, x1, x2)

  # rs2 from MEM/WB and rs1 from EX/MEM at the same time
  TEST_CASE(7, x4, 1,   addi x2, x0, 3; addi x1, x0, 4; sub x4, x1, x2)

  # A write to x0 must not be forwarded
  TEST_CASE(8, x2, 0,   addi x0, x0, 5; add x2, x0, x0)
  TEST_CASE(9, x2, 0,   addi x0, x0, 5; nop; add x2, x0, x0)

  # Forwarding into store data, read back
  TEST_CASE(10, x2, 0x55, la x5, tdat; addi x1, x0, 0x55; sw x1, 0(x5); lw x2, 0(x5))

  # Forwarding into the store address
  TEST_CASE(11, x2, 0x66, la x5, tdat; addi x6, x0, 0x66; addi x5, x5, 4; sw x6, 0(x5); lw x2, 0(x5))

  # Forwarding into a branch comparison (not taken, then taken)
  TEST_CASE(12, x2, 1,  li x2, 0; addi x1, x0, 1; beq x1, x0, fail; addi x2, x0, 1)
  TEST_CASE(13, x2, 2,  li x2, 0; addi x1, x0, 1; bne x1, x0, 1f; j fail; 1: addi x2, x0, 2)

  # Forwarding into a JALR target and its link register
  TEST_CASE(14, x2, 3,  li x2, 0; la x1, 1f; jalr x0, 0(x1); j fail; 1: addi x2, x0, 3)

  # The link value of JAL forwarded to the next instruction
  TEST_CASE(15, x2, 1,  jal x1, 1f; 1: la x6, 1b; sub x2, x1, x6; addi x2, x2, 1)

  # LUI / AUIPC results forwarded
  TEST_CASE(16, x2, 0x12345, lui x1, 0x12345; srli x2, x1, 12)

  # A long dependency chain, every instruction depending on the previous one
  TEST_CASE(17, x1, 21, li x1, 1; addi x1, x1, 2; addi x1, x1, 3; addi x1, x1, 4; addi x1, x1, 5; addi x1, x1, 6)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat: .word 0, 0, 0, 0
RVTEST_DATA_END
