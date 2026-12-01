# mmio.S - uncached accesses to the testbench scratch register (0x1000_0010).
#
# Stores go through the write buffer; an uncached load must wait until every
# older store has reached the bus, so it always returns the last value
# written. Implementation-specific (Spike has no device there), so not part
# of lockstep.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  li x6, 0x10000010

  # Store then load back
  TEST_CASE(2, x2, 0x12345678, li x1, 0x12345678; sw x1, 0(x6); lw x2, 0(x6))

  # Several stores in a row (more than the write buffer holds): the load
  # sees the last one
  TEST_CASE(3, x2, 6, li x1, 1; sw x1, 0(x6); li x1, 2; sw x1, 0(x6); \
                      li x1, 3; sw x1, 0(x6); li x1, 4; sw x1, 0(x6); \
                      li x1, 5; sw x1, 0(x6); li x1, 6; sw x1, 0(x6); lw x2, 0(x6))

  # The uncached load result feeds the next instruction (load-use stall)
  TEST_CASE(4, x2, 12, lw x1, 0(x6); add x2, x1, x1)

  # Byte and halfword stores merge into the register by byte lane
  TEST_CASE(5, x2, 0x000000ff, li x1, -1; sb x1, 0(x6); lw x2, 0(x6))
  TEST_CASE(6, x2, 0xabcd00ff, li x1, 0xabcd; sh x1, 2(x6); lw x2, 0(x6))
  TEST_CASE(7, x2, 0xffffffab, lb x2, 3(x6))
  TEST_CASE(8, x2, 0x0000abcd, lhu x2, 2(x6))

  # Cached memory is unaffected by the uncached traffic, and a cached store
  # followed by an uncached load keeps program order on the bus
  la x8, word
  TEST_CASE(9, x2, 0x55, li x1, 0x55; sw x1, 0(x8); sw x1, 0(x6); lw x2, 0(x8))
  TEST_CASE(10, x2, 0x55, lw x2, 0(x6))

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
word: .word 0
RVTEST_DATA_END
