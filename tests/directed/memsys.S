# memsys.S - memory-system cases written as plain RV32I programs, so they
# also run in lockstep with Spike.
#
#   - lines that share a cache index (2 KB and 4 KB apart) keep their own data;
#   - a store to a conflicting line does not touch the cached one;
#   - a burst of 16 back-to-back stores (more than the write buffer holds) to
#     lines that are not cached: every store must reach memory once. The
#     values are distinct powers of two, so a lost or repeated store changes
#     the sum read back. The burst runs twice, to two buffers: on the second
#     pass its code is already in the instruction cache, so the stores really
#     issue one per cycle (on the first pass each instruction refill waits for
#     the write buffer to drain);
#   - the same burst to lines that are cached, so stores hit while the write
#     buffer is full.

#include "hazard.h"

RVTEST_RV32M
RVTEST_CODE_BEGIN

  la x10, conflict
  li x11, 2048
  add x12, x10, x11          # +2 KB: same index in a 2 KB cache
  add x13, x12, x11          # +4 KB: same index in a 2 or 4 KB cache

  # Lines that share an index keep their own data
  TEST_CASE(2, x2, 0x11, li x1, 0x11; sw x1, 0(x10); li x1, 0x22; sw x1, 0(x12); \
                         li x1, 0x33; sw x1, 0(x13); lw x2, 0(x10))
  TEST_CASE(3, x2, 0x22, lw x2, 0(x12))
  TEST_CASE(4, x2, 0x33, lw x2, 0(x13))
  TEST_CASE(5, x2, 0x11, lw x2, 0(x10))

  # The line at x10 is cached; a store to the same offset region of x12
  # misses and must not change it
  TEST_CASE(6, x2, 0x11, li x1, 0x44; sw x1, 4(x12); lw x2, 0(x10))
  TEST_CASE(7, x2, 0,    lw x2, 4(x10))
  TEST_CASE(8, x2, 0x44, lw x2, 4(x12))

  # Store burst, twice (x15 = pass)
  la x14, burst
  li x15, 2
2:
  li x16, 0x0001
  li x17, 0x0002
  li x18, 0x0004
  li x19, 0x0008
  li x20, 0x0010
  li x21, 0x0020
  li x22, 0x0040
  li x23, 0x0080
  li x24, 0x0100
  li x25, 0x0200
  li x26, 0x0400
  li x27, 0x0800
  li x28, 0x1000
  li x29, 0x2000
  li x30, 0x4000
  li x31, 0x8000
  sw x16, 0(x14)
  sw x17, 4(x14)
  sw x18, 8(x14)
  sw x19, 12(x14)
  sw x20, 16(x14)
  sw x21, 20(x14)
  sw x22, 24(x14)
  sw x23, 28(x14)
  sw x24, 32(x14)
  sw x25, 36(x14)
  sw x26, 40(x14)
  sw x27, 44(x14)
  sw x28, 48(x14)
  sw x29, 52(x14)
  sw x30, 56(x14)
  sw x31, 60(x14)
  addi x14, x14, 64
  addi x15, x15, -1
  bnez x15, 2b

  # Read both bursts back (the lines were never cached, so these refill
  # from memory) and add them up
  la x6, burst
  li x4, 0
  li x5, 32
1:
  lw x1, 0(x6)
  add x4, x4, x1
  addi x6, x6, 4
  addi x5, x5, -1
  bnez x5, 1b
  TEST_CASE(9, x4, 0x1fffe, nop)

  # Store burst to lines that ARE cached: 16 back-to-back stores that hit,
  # more than the write buffer holds, so stores hit while it is full (found
  # missing by the mutation campaign: dropping such a store went unseen).
  # Two passes to the same lines; the second (code already in the
  # instruction cache) writes values half the size, 1 << k, so a store of
  # it that is lost leaves the first pass's 2 << k and changes the sum.
  la x14, burst2
  lw x1, 0(x14)              # bring the 4 lines into the data cache
  lw x1, 16(x14)
  lw x1, 32(x14)
  lw x1, 48(x14)
  li x15, 2
3:
  addi x9, x15, -1           # shift: 1 on the first pass, 0 on the second
  li x16, 0x0001
  li x17, 0x0002
  li x18, 0x0004
  li x19, 0x0008
  li x20, 0x0010
  li x21, 0x0020
  li x22, 0x0040
  li x23, 0x0080
  li x24, 0x0100
  li x25, 0x0200
  li x26, 0x0400
  li x27, 0x0800
  li x28, 0x1000
  li x29, 0x2000
  li x30, 0x4000
  li x31, 0x8000
  sll x16, x16, x9
  sll x17, x17, x9
  sll x18, x18, x9
  sll x19, x19, x9
  sll x20, x20, x9
  sll x21, x21, x9
  sll x22, x22, x9
  sll x23, x23, x9
  sll x24, x24, x9
  sll x25, x25, x9
  sll x26, x26, x9
  sll x27, x27, x9
  sll x28, x28, x9
  sll x29, x29, x9
  sll x30, x30, x9
  sll x31, x31, x9
  sw x16, 0(x14)
  sw x17, 4(x14)
  sw x18, 8(x14)
  sw x19, 12(x14)
  sw x20, 16(x14)
  sw x21, 20(x14)
  sw x22, 24(x14)
  sw x23, 28(x14)
  sw x24, 32(x14)
  sw x25, 36(x14)
  sw x26, 40(x14)
  sw x27, 44(x14)
  sw x28, 48(x14)
  sw x29, 52(x14)
  sw x30, 56(x14)
  sw x31, 60(x14)
  addi x15, x15, -1
  bnez x15, 3b

  # Read back through the cache (the lines are still cached) and add up
  la x6, burst2
  li x4, 0
  li x5, 16
1:
  lw x1, 0(x6)
  add x4, x4, x1
  addi x6, x6, 4
  addi x5, x5, -1
  bnez x5, 1b
  TEST_CASE(10, x4, 0xffff, nop)

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
  .align 12
conflict: .space 8192
burst:    .space 128
burst2:   .space 64
RVTEST_DATA_END
