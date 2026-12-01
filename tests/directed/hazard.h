// hazard.h - shared setup for the directed hazard tests.
//
// The tests use the riscv-tests "p" environment: TEST_CASE(n, reg, value, code)
// runs `code`, then fails the test with code n unless `reg` == `value`.
// TESTNUM (gp / x3) and x7 are reserved by those macros.
//
// TRAP_RECORDER defines an mtvec_handler that stores mcause, mepc and mtval
// in s9, s10 and s11, counts traps in s8, and resumes at mepc + s7. Tests set
// s7 = 4 to resume after the faulting instruction, or s7 = 8 to also skip the
// instruction behind it (to prove that instruction never ran). ECALL is
// reserved by the environment for ending the test, so traps are raised with
// EBREAK, misaligned accesses and illegal instructions.

#ifndef HAZARD_H
#define HAZARD_H

#include "riscv_test.h"
#include "test_macros.h"

#define TRAP_RECORDER            \
  .align 2;                      \
mtvec_handler:                   \
  csrr s9, mcause;               \
  csrr s10, mepc;                \
  csrr s11, mtval;               \
  addi s8, s8, 1;                \
  add t5, s10, s7;               \
  csrw mepc, t5;                 \
  mret;

#endif
