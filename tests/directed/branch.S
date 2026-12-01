# branch.S - control hazards: instructions behind a taken branch or jump are
# fetched and must be squashed without any side effect.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  la s0, tdat

  # A branch in the shadow of a taken branch must not execute
  TEST_CASE(2, x2, 1, li x2, 0; li x1, 1; bne x1, x0, 1f; beq x0, x0, fail; 1: addi x2, x0, 1)

  # Two squashed ALU instructions behind a jump
  TEST_CASE(3, x5, 0, li x5, 0; j 1f; addi x5, x5, 1; addi x5, x5, 1; 1: nop)

  # A squashed store must not reach memory
  TEST_CASE(4, x2, 0, sw x0, 0(s0); li x1, 99; j 1f; sw x1, 0(s0); 1: lw x2, 0(s0))

  # A squashed CSR write must not happen
  TEST_CASE(5, x2, 7, li x1, 7; csrw mscratch, x1; li x1, 8; j 1f; csrw mscratch, x1; 1: csrr x2, mscratch)

  # A squashed divide must not hold up or corrupt the divide that follows
  TEST_CASE(6, x3, 6, li x1, 42; li x2, 7; j 1f; div x3, x1, x0; 1: div x3, x1, x2)

  # A squashed load (would be misaligned and trap) has no effect
  TEST_CASE(7, x2, 5, li x2, 5; addi x6, s0, 1; j 1f; lw x2, 0(x6); 1: nop)

  # Branch whose target is the next instruction (taken, no change of path)
  TEST_CASE(8, x2, 1, li x2, 0; beq x0, x0, 1f; 1: addi x2, x2, 1)

  # A backwards loop: 10 iterations
  TEST_CASE(9, x2, 10, li x2, 0; li x1, 10; 1: addi x2, x2, 1; addi x1, x1, -1; bnez x1, 1b)

  # Back-to-back taken branches
  TEST_CASE(10, x2, 3, li x2, 0; beq x0, x0, 1f; j fail; 1: addi x2, x2, 1; beq x0, x0, 2f; j fail; 2: addi x2, x2, 2)

  # JAL / JALR call and return with a squashed instruction after each
  TEST_CASE(11, x2, 5, li x2, 0; jal ra, sub11; addi x2, x2, 1; j 1f; sub11: addi x2, x2, 4; ret; addi x2, x2, 100; 1: nop)

  # FENCE.I squashes the instructions fetched after it (they are refetched)
  TEST_CASE(12, x2, 2, li x2, 0; addi x2, x2, 1; fence.i; addi x2, x2, 1)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat: .word 0, 0, 0, 0
RVTEST_DATA_END
