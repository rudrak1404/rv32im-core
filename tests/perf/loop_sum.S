# loop_sum.S - a small loop-heavy workload for make perf.
#
# 200 times: sum a 64-word array (a 64-iteration inner loop with a load-use
# pair), then call and return from a leaf function. Branch-heavy and cache
# friendly, so it shows the predictor's effect and the caches' warm-up cost.
# Not a substitute for CoreMark (plan: make perf on CoreMark later).

#include "riscv_test.h"
#include "test_macros.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  li s0, 200
outer:
  la a0, arr
  li a1, 64
  li a2, 0
inner:
  lw t0, 0(a0)
  add a2, a2, t0
  addi a0, a0, 4
  addi a1, a1, -1
  bnez a1, inner
  call leaf
  addi s0, s0, -1
  bnez s0, outer

  # self-check: the last sum is 64 * 3, and the leaf returned it plus one
  TEST_CASE(2, a2, 192, nop)
  TEST_CASE(3, a3, 193, nop)
  TEST_PASSFAIL

leaf:
  addi a3, a2, 1
  ret

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
arr: .fill 64, 4, 3
RVTEST_DATA_END
