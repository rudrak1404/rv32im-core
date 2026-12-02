# sysregs.S - CSR and bus behaviour this core defines (docs/spec.md) but
# Spike models differently, so not part of lockstep:
#   mip reads 0 and ignores writes (Spike's timer sets MTIP); mstatush reads
#   0; mcause and mtval hold any value written; a write to a read-only CSR
#   (cycle) is an illegal instruction; a byte store to the console;
#   bus errors are ignored: a store to a hole is dropped and a load from a
#   hole returns the slave's data (0 from the testbench slaves), no trap
#   (Spike raises an access fault).

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  li s8, 0                             # trap count (TRAP_RECORDER)
  li s7, 4                             # resume after the faulting instruction

  # mip: reads 0, writes ignored
  TEST_CASE(2, x2, 0, li x1, -1; csrw mip, x1; csrr x2, mip)
  TEST_CASE(3, x2, 0, li x1, -1; csrs mip, x1; csrr x2, mip)

  # mstatush: reads 0
  TEST_CASE(4, x2, 0, li x1, -1; csrw mstatush, x1; csrr x2, mstatush)

  # mcause and mtval: read/write, every bit
  TEST_CASE(5, x2, 0x8000abcd, li x1, 0x8000abcd; csrw mcause, x1; csrr x2, mcause)
  TEST_CASE(6, x2, 0x12345678, li x1, 0x12345678; csrw mtval, x1; csrr x2, mtval)

  # cycle is read-only: a write is an illegal instruction (mcause 2)
  TEST_CASE(7, s9, CAUSE_ILLEGAL_INSTRUCTION, li s9, 0; csrw cycle, x1)
  TEST_CASE(8, s8, 1, nop)

  # console: a byte store prints one character
  TEST_CASE(9, s8, 1, li x6, 0x10000000; li x1, 0x2e; sb x1, 0(x6))

  # bus errors are ignored: no trap, the store is dropped, the load returns
  # the slave's data
  li x6, 0x20000000                    # nothing mapped there (DECERR)
  TEST_CASE(10, s8, 1, li x1, 0x55; sw x1, 0(x6))
  TEST_CASE(11, x2, 0, li x2, 7; lw x2, 0(x6))
  TEST_CASE(12, s8, 1, nop)

  TEST_PASSFAIL

  TRAP_RECORDER

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
