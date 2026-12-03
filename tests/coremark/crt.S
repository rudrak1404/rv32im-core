# crt.S - start-up code for C programs on tb_top (CoreMark).
#
# Sets gp, sp and mtvec, clears .bss, calls main, then ends the test through
# tohost: 1 when main returns, (1 << 1) | 1 (fail, code 1) on any trap.
# CoreMark checks its own results; scripts/coremark_run.py reads them from
# the console output.

  .section .text.init, "ax"
  .globl _start
_start:
  .option push
  .option norelax
  la gp, __global_pointer$
  .option pop
  la sp, __stack_top
  la t0, trap
  csrw mtvec, t0

  la t0, __bss_start
  la t1, __bss_end
1:
  bgeu t0, t1, 2f
  sw zero, 0(t0)
  addi t0, t0, 4
  j 1b
2:
  call main

  li t0, 1
  la t1, tohost
  sw t0, 0(t1)
3:
  j 3b

  .align 2
trap:
  li t0, 3
  la t1, tohost
  sw t0, 0(t1)
4:
  j 4b

  .section .tohost, "aw", @progbits
  .align 6
  .globl tohost
tohost:
  .word 0, 0
  .align 6
  .globl fromhost
fromhost:
  .word 0, 0
