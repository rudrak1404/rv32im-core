# counters.S - minstret / mcycle counting and mcountinhibit.
#
# Only differences between two reads are checked, never absolute values, so
# the same program also matches Spike in lockstep.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  csrwi mcountinhibit, 0

  # minstret counts every retired instruction between the two reads
  TEST_CASE(2, x2, 4, csrr x4, minstret; nop; nop; nop; csrr x5, minstret; sub x2, x5, x4)

  # Each instruction of a dependent chain counts once, stalls do not count
  TEST_CASE(3, x2, 3, la x6, tdat; csrr x4, minstret; lw x1, 0(x6); add x1, x1, x1; csrr x5, minstret; sub x2, x5, x4)

  # mcountinhibit.IR stops minstret
  TEST_CASE(5, x2, 0, csrsi mcountinhibit, 4; csrr x4, minstret; nop; nop; csrr x5, minstret; csrci mcountinhibit, 4; sub x2, x5, x4)

  # mcountinhibit.CY stops mcycle
  TEST_CASE(6, x2, 0, csrsi mcountinhibit, 1; csrr x4, mcycle; nop; nop; csrr x5, mcycle; csrci mcountinhibit, 1; sub x2, x5, x4)

  # mcycle runs again once CY is cleared
  TEST_CASE(7, x2, 1, csrr x4, mcycle; nop; nop; csrr x5, mcycle; sltu x2, x4, x5)

  # mcountinhibit reads back only CY and IR
  TEST_CASE(8, x2, 5, li x1, -1; csrw mcountinhibit, x1; csrr x2, mcountinhibit; csrwi mcountinhibit, 0)

  # A write to minstret replaces the increment of the writing instruction
  TEST_CASE(9, x2, 100, li x1, 100; csrw minstret, x1; csrr x2, minstret)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat: .word 5
RVTEST_DATA_END
