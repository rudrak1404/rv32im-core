# hpm.S - the performance monitor counters (mhpmcounter3-6, mhpmevent).
#
# Implementation-specific: Spike reads these CSRs as 0, so this test is not
# part of lockstep. Every check holds in all configurations (caches or not,
# predictor or not).

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  # The event selectors are fixed and read their event id; the others read 0
  TEST_CASE(2, x2, 1, csrr x2, mhpmevent3)
  TEST_CASE(3, x2, 4, csrr x2, mhpmevent6)
  TEST_CASE(4, x2, 0, csrr x2, mhpmevent7)
  TEST_CASE(5, x2, 0, csrr x2, mhpmevent31)

  # Writes to an event selector are ignored
  TEST_CASE(6, x2, 1, li x1, 9; csrw mhpmevent3, x1; csrr x2, mhpmevent3)

  # Counters 7-31 read 0 and ignore writes
  TEST_CASE(7, x2, 0, li x1, 9; csrw mhpmcounter7, x1; csrr x2, mhpmcounter7)
  TEST_CASE(8, x2, 0, csrr x2, mhpmcounter31h)

  # A counter write reads back (no branch or jump in between)
  TEST_CASE(9,  x2, 1000, li x1, 1000; csrw mhpmcounter4, x1; csrr x2, mhpmcounter4)
  TEST_CASE(10, x2, 7,    li x1, 7;    csrw mhpmcounter4h, x1; csrr x2, mhpmcounter4h)

  # mcountinhibit has no bits for these counters
  TEST_CASE(11, x2, 0, li x1, 0x78; csrs mcountinhibit, x1; csrr x2, mcountinhibit)

  # A loop of 10 iterations retires exactly 10 branches. Mispredictions:
  # at least the exit, at most every branch.
  csrw mhpmcounter4, zero
  csrw mhpmcounter4h, zero
  csrw mhpmcounter3, zero
  li x1, 10
1:
  addi x1, x1, -1
  bnez x1, 1b
  csrr x10, mhpmcounter4
  csrr x11, mhpmcounter3
  TEST_CASE(12, x10, 10, nop)
  TEST_CASE(13, x2, 1, sltu x2, zero, x11)
  TEST_CASE(14, x2, 1, sltiu x2, x11, 11)

  # A JAL counts as a control-flow instruction too
  csrw mhpmcounter4, zero
  jal x1, 2f
2:
  csrr x10, mhpmcounter4
  TEST_CASE(15, x10, 1, nop)

  # A load from a line not touched before misses at most once (0 without
  # caches); a second load from the same line does not miss.
  la x6, fresh
  csrr x12, mhpmcounter6
  lw x5, 0(x6)
  csrr x13, mhpmcounter6
  lw x5, 4(x6)
  csrr x14, mhpmcounter6
  TEST_CASE(16, x2, 1, sub x2, x13, x12; sltiu x2, x2, 2)
  TEST_CASE(17, x2, 0, sub x2, x14, x13)

  # A write to one counter leaves the others alone, low and high halves
  # (killed the mutation-campaign mutant that wrote all four at once)
  csrw mhpmcounter4, zero
  csrw mhpmcounter6, zero
  csrw mhpmcounter6h, zero
  li x1, 0x5A5A5A5A
  csrw mhpmcounter3, x1
  csrw mhpmcounter5h, x1
  csrr x10, mhpmcounter4
  csrr x11, mhpmcounter6
  csrr x12, mhpmcounter6h
  TEST_CASE(18, x2, 1, sltiu x2, x10, 100)
  TEST_CASE(19, x2, 1, sltiu x2, x11, 100)
  TEST_CASE(20, x12, 0, nop)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  .align 6
fresh: .word 1, 2, 3, 4
RVTEST_DATA_END
