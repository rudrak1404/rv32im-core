# trap.S - precise exceptions in the middle of hazards.
#
# The handler (TRAP_RECORDER) records mcause / mepc / mtval in s9 / s10 / s11,
# counts traps in s8 and resumes after the faulting instruction.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  la s0, tdat
  li s8, 0
  li s7, 4

  # Trap inside a load-use stall: the loaded value is an odd address
  TEST_CASE(2, s9, CAUSE_MISALIGNED_LOAD, lw x1, 4(s0); lw x2, 0(x1))
  TEST_CASE(3, s11, 0x80000101, nop)        # mtval = the misaligned address
  TEST_CASE(4, s8, 1, nop)

  # The instruction before a faulting one completes; the one behind it is
  # squashed (the handler skips it, so it can only have run if it leaked)
  TEST_CASE(5, x2, 1, li s7, 8; li x2, 0; li x5, 0; addi x2, x2, 1; ebreak; addi x5, x5, 1; li s7, 4)
  TEST_CASE(6, x5, 0, nop)
  TEST_CASE(7, s9, CAUSE_BREAKPOINT, nop)

  # mepc and mtval for EBREAK (mtval = pc of the ebreak)
  TEST_CASE(8, x2, 0, la x1, 1f; 1: ebreak; sub x2, s10, x1)
  TEST_CASE(9, x2, 0, sub x2, s11, s10)

  # A store directly behind a faulting instruction must not write
  TEST_CASE(10, x2, 0, li s7, 8; sw x0, 8(s0); li x1, 77; .word 0xFFFFFFFF; sw x1, 8(s0); li s7, 4; lw x2, 8(s0))
  TEST_CASE(11, s9, CAUSE_ILLEGAL_INSTRUCTION, nop)
  TEST_CASE(12, s11, 0xFFFFFFFF, nop)       # mtval = the illegal instruction

  # An older store completes even though the next instruction faults
  TEST_CASE(13, x2, 77, li x1, 77; sw x1, 8(s0); .word 0x00000000; lw x2, 8(s0))

  # A divide in progress when the next instruction is illegal
  TEST_CASE(14, x3, 6, li x1, 42; li x2, 7; div x3, x1, x2; .word 0x00000000; nop)

  # Misaligned jump target: the JALR traps, the next instruction is squashed
  TEST_CASE(15, s9, CAUSE_MISALIGNED_FETCH, la x1, 1f; addi x1, x1, 2; li x5, 0; jalr x0, 0(x1); addi x5, x5, 1; 1: nop)
  TEST_CASE(16, x5, 1, nop)                 # the handler resumed after the jalr
  TEST_CASE(17, x2, 0, la x1, 2f; addi x1, x1, 2; jalr x0, 0(x1); 2: nop; sub x2, s11, x1)

  # Misaligned store: no memory change, cause and mtval correct
  TEST_CASE(18, x2, 0x1234, li x1, 0x1234; sw x1, 12(s0); li x1, -1; addi x6, s0, 13; sh x1, 0(x6); lw x2, 12(s0))
  TEST_CASE(19, s9, CAUSE_MISALIGNED_STORE, nop)

  # CSR access to a missing CSR is illegal, and a write to a read-only CSR too
  TEST_CASE(20, s9, CAUSE_ILLEGAL_INSTRUCTION, csrr x1, 0x7C0)
  TEST_CASE(21, s9, CAUSE_ILLEGAL_INSTRUCTION, li s9, 0; csrw mhartid, x0)
  TEST_CASE(22, x2, 0, li s9, 0; csrr x2, mhartid; add x2, x2, s9)   # read-only read is fine

  # Trap count: cases 2, 5, 8, 10, 13, 14, 15, 17, 18, 20 and 21 raised one each
  TEST_CASE(23, s8, 11, nop)

  TEST_PASSFAIL

  TRAP_RECORDER

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
tdat:
  .word 0
  .word 0x80000101      # an odd address
  .word 0
  .word 0
RVTEST_DATA_END
