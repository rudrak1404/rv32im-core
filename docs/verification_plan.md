# Verification plan

Eight layers, each catching bugs the one before it misses. Layer 8 tests the
testbench itself. Status as of 2026-11-30, for the system configuration
(core + caches + AXI4-Lite, predictor on) unless stated.

| # | Layer | Command | Status |
| --- | --- | --- | --- |
| 1 | Unit tests per block | make unit | Done: ALU, branch, decoder, MUL, DIV, register file |
| 2 | Directed tests | make directed, make hw | Done: 7 programs (also in lockstep) + 2 core-specific programs |
| 3 | ISA compliance | make isa, make compliance | Done: riscv-tests 63 of 63 (3 skips by design); riscv-arch-test 3.10.0 63 of 63 |
| 4 | Lockstep with Spike | make lockstep | Done: 72 of 73 programs match per instruction (21,462 instructions), 1 known spec difference; same with caches off and with 50 % AXI stalls |
| 5 | Constrained-random programs | make random | Done: 1,000 of 1,000 programs match Spike (409,709 instructions) with the AXI slave stalling 40 % of the time; also 1,000 of 1,000 on the core before the caches. riscv-dv later |
| 6 | UVM and coverage | make uvm | Needs a commercial simulator license |
| 7 | Formal | make formal | Needs SymbiYosys (or JasperGold). RVFI port is in place |
| 8 | Mutation testing | make negctl, later make mutation | 18 of 18 hand-made mutants killed (10 pipeline, 8 predictor/cache/bus); scripted campaign of about 100 later |

## Layer 1: unit tests

Each testbench in tb/unit has its own reference model, written separately from
the RTL, and prints `UNIT PASS` only if every check passed.

| Testbench | Block | Stimulus | Checks |
| --- | --- | --- | --- |
| tb_alu | rv_alu, rv_branch | every shift amount (0-63, upper bits ignored), every op on every pair of 9 corner values, 200,000 random | 204,987 |
| tb_decoder | rv_decoder | every opcode x funct3 x funct7 (131,072 combinations, twice with random fields) plus SYSTEM encodings | 262,152 (13,614 legal) |
| tb_muldiv | rv_mul, rv_div | MUL: every op x 10x10 corners then 100,000 random, one per cycle, plus a hold check. DIV: every op x 10x10 corners, 4,000 random, exact latency, ack, kill | 104,802 |
| tb_regfile | rv_regfile | 200,000 random cycles, x0, write-first bypass | 200,000 |

## Layer 2: directed hazard tests

Self-checking assembly in tests/directed, using the riscv-tests environment.
Each case fails the test with its own number.

| Program | Covers |
| --- | --- |
| fwd.S | EX/MEM, MEM/WB and register-file bypass; both stages holding the same register; mixed sources; x0 never forwarded; store data and address; branch compare; JALR target; JAL link; LUI |
| load_use.S | load-use into ALU, store data, branch, JALR target, next load address; sign/zero extension; load to x0; CSR read used directly |
| muldiv.S | dependent and independent MULs back to back; MUL after a load; DIV forwarded from MEM; DIV after a load; dependent DIVs; DIV/MUL/REM chain; x/0 and overflow |
| branch.S | branch in a branch shadow; squashed ALU, store, CSR write, DIV and misaligned load; loops; back-to-back taken branches; call/return; FENCE.I |
| memsys.S | lines that share a cache index (2 KB and 4 KB apart); a store miss next to a cached line; two bursts of 16 back-to-back stores to uncached lines, read back by refill |
| counters.S | minstret counts retired instructions, not stall cycles (load-use case); mcycle advances; mcountinhibit CY and IR stop each counter; only legal bits stick; a CSR write to minstret |
| trap.S | trap inside a load-use stall; younger instruction squashed; older store completes; DIV then illegal; misaligned jump target (mtval); misaligned store (no write); missing and read-only CSRs; mepc/mtval values |

## Layer 3: ISA tests

riscv-tests rv32ui, rv32um and rv32mi (66 programs, pinned commit in
scripts/fetch_deps.sh): 63 pass in every configuration, 3 cannot pass by
design and are reported as SKIP with the reason:

- rv32ui-p-ma_data: expects misaligned loads and stores to work in hardware.
- rv32mi-p-pmpaddr: needs PMP.
- rv32mi-p-breakpoint: assumes the Sdtrig CSRs exist.

riscv-arch-test 3.10.0 through RISCOF (make compliance), signatures compared
with Spike configured like the core: 63 of 63 pass (I 39, M 8, Zifencei 1,
privilege 15), results/compliance_report.txt; also 63 of 63 without caches and
with 40 % AXI stalls. The tests are assembled with
-mno-relax, otherwise arch_test.h leaves 2-byte c.nop padding that a core
without C cannot run (bug_log.md #12).

Negative check: the div_by_zero_sign mutant fails div-01 and mepc_off_by_4
fails 15 privilege tests. store_not_killed_by_trap passes all 63: the suite
never places a store behind a trapping instruction where the extra write would
change the signature. trap.S and lockstep catch it, so compliance alone is not
enough.

## Layer 4: lockstep with Spike

scripts/lockstep.py runs a program on the core (+trace) and on Spike
(--log-commits) and compares every retired instruction: PC, instruction,
destination register value, memory address and data, and traps. Reads of
implementation-defined CSRs and of the counters are masked (spec.md, section
8). The core's trace ends with the store to tohost. make lockstep runs the
directed tests and riscv-tests: 72 of 73 match (21,462 instructions) with
caches, without caches, and with the AXI slave stalling half the time;
rv32mi-p-breakpoint differs because Spike keeps tselect. Mutants diverge from
Spike, for example store_not_killed_by_trap in 30 of 30 random programs.

## Layer 5: constrained-random programs

scripts/gen_random.py writes random RV32IM programs: ALU, loads and stores to a
data buffer, branches and jumps, MUL/DIV with corner operands, legal and
illegal CSR accesses, and traps (the handler skips the faulting instruction).
x28-x31 are reserved for the loop counter, buffer base and the environment's
trap vector. make random runs 1,000 seeds through lockstep. Current result,
system configuration with the AXI slave stalling 40 % of the time
(SIMARGS="+axi_stall=40 +axi_seed=3"): 1,000 of 1,000 match, 409,709
instructions, 0 mismatches (results/random_report.txt). Before the caches
existed, the core with one-cycle memories also matched 1,000 of 1,000.

## Configurations and the memory system

Every suite runs on the system configuration by default: rv_top (core,
I-cache, D-cache, AXI4-Lite master) with the testbench's AXI memory. Make
variables select the others:

| Variable | Values | What it changes |
| --- | --- | --- |
| CACHED | 1 (default), 0 | 0: rv_core alone with one-cycle memories (the formal configuration) |
| BPRED | 1 (default), 0 | 0: no branch predictor |
| ICACHE, DCACHE | 2048 (default), down to 32 | cache sizes; 64 gives 4-line caches that evict all the time |
| SIMARGS | +axi_stall=N +axi_seed=S | the AXI slave holds back each ready/valid with probability N % |

The AXI slave also checks the master's side of the handshake rules (a valid
stays up with a stable payload until its ready).

tests/hw holds tests of features Spike does not model, so they are not part
of lockstep (make hw):

| Program | Covers |
| --- | --- |
| hpm.S | mhpmevent ids and ignored writes, unimplemented counters read 0, counter writes, mcountinhibit bits 3-31 read 0, exact branch count of a loop, mispredictions within bounds, a JAL counts, D-cache miss counter |
| mmio.S | uncached scratch register at 0x1000_0010: load after store, six stores then a load (write buffer ordering), load-use on an uncached load, byte and halfword lanes, cached and uncached traffic in program order |

## Testbench checks on every retired instruction

tb/tb_top.sv keeps a shadow register file built from the RVFI trace and stops
the run if:

- a reported source operand differs from the architectural register value;
- a retired PC is not the previous instruction's next PC;
- x0 is reported as written with a nonzero value.

These checks were added after a negative control showed that stale operand
values in the retire trace were otherwise invisible (see bug_log.md).

## Layer 8: negative controls

scripts/negative_controls.py applies one hand-made bug at a time to a copy of
the RTL, rebuilds, and runs all directed tests and riscv-tests. A mutant is
killed when at least one test fails. Current result: 10 of 10 killed
(results/negative_controls.txt).

| Mutant | What it breaks |
| --- | --- |
| no_load_use_stall | late-result stall removed |
| fwd_priority_swapped | MEM/WB wins over EX/MEM |
| no_operand_refresh_in_hold | operands go stale while EX waits |
| store_not_killed_by_trap | a younger store writes when an older instruction traps |
| branch_shadow_not_flushed | the ID instruction behind a taken branch executes |
| no_regfile_bypass | write-first bypass removed |
| mul_not_late | MUL treated as an EX result |
| div_by_zero_sign | signed x/0 gets its sign flipped |
| mepc_off_by_4 | mepc saves pc + 4 |
| x0_write_enabled | decoder lets rd = x0 be written |
| mispredict_checked_against_pc4 | EX ignores the prediction: predicted-taken paths are never repaired |
| dcache_store_hit_not_written | a store hit does not update the cached line |
| dcache_tag_ignored | any valid line hits, whatever its tag |
| dcache_fill_words_swapped | refill writes words 0 and 1 swapped |
| write_buffer_overflow | stores enter the write buffer when it is full |
| icache_tag_ignored | any valid instruction line hits |
| icache_not_flushed_by_fence_i | FENCE.I leaves stale instructions in the cache |
| read_overtakes_write_buffer | a read starts while stores are still buffered |

The first run left dcache_tag_ignored and write_buffer_overflow alive: no test
touched two lines with the same index, and no test stored fast enough to fill
the write buffer (on a cold run each instruction refill waits for the buffer
to drain, so the stores reach it four at a time). memsys.S was written for
these two gaps and kills both.

Predictor mutants that only cost cycles (a wrong counter update, a BTB that
never hits) are not functional bugs, because EX repairs every wrong
prediction, so no functional test can kill them. They show up as a worse CPI
in make perf, which has no pass/fail threshold yet.

## Coverage waivers (so far)

- rv_div kill while busy: unreachable in the pipeline. Once a divide has
  started, every older instruction has left MEM, so nothing older can trap and
  flush it. The kill input only matters in the start cycle (div_start is gated
  by the trap redirect). The unit test still checks kill.
