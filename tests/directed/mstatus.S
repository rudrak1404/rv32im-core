# mstatus.S - MIE and MPIE through a trap and MRET.
#
# Trap entry: MPIE = MIE, MIE = 0. MRET: MIE = MPIE, MPIE = 1. This core
# takes no interrupts, so MIE only changes what mstatus reads; the handler
# records mstatus as it sees it, and lockstep compares every read with Spike.
# (Added after the mutation campaign: a trap entry that left MIE set survived
# every other test, because no handler read mstatus.)

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  li s8, 0                                         # traps taken

  # MIE = 1 before the trap: the handler sees MIE = 0, MPIE = 1;
  # after MRET, MIE = MPIE = 1
  TEST_CASE(2, x2, 0x80, csrsi mstatus, 8; ebreak; andi x2, s9, 0x88)
  TEST_CASE(3, x2, 0x88, csrr x2, mstatus; andi x2, x2, 0x88)

  # MIE = 0 before the trap: the handler sees MIE = MPIE = 0;
  # after MRET, MIE = 0 and MPIE = 1
  TEST_CASE(4, x2, 0x00, csrci mstatus, 8; ebreak; andi x2, s9, 0x88)
  TEST_CASE(5, x2, 0x80, csrr x2, mstatus; andi x2, x2, 0x88)

  # MPP reads 11 (machine mode) throughout
  TEST_CASE(6, x2, 0x1800, li x1, 0x1800; and x2, s9, x1)
  TEST_CASE(7, s8, 2, nop)

  TEST_PASSFAIL

  .align 2
mtvec_handler:
  csrr s9, mstatus
  addi s8, s8, 1
  csrr t5, mepc
  addi t5, t5, 4
  csrw mepc, t5
  mret

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
