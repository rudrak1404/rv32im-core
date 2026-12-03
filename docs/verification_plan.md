# Verification plan

Nine layers, each catching bugs the one before it misses. Layer 8 tests the
testbench itself; layer 9 checks the layout's netlist. Status as of 2026-12-03
(week 7: the RTL with the multiplier's operand isolation, docs/low_power.md),
for the system configuration (core + caches + AXI4-Lite, predictor on)
unless stated.

| # | Layer | Command | Status |
| --- | --- | --- | --- |
| 1 | Unit tests per block | make unit | Done: ALU, branch, decoder, MUL, DIV, register file |
| 2 | Directed tests | make directed, make hw | Done: 9 programs (also in lockstep) + 3 core-specific programs |
| 3 | ISA compliance | make isa, make compliance | Done: riscv-tests 63 of 63 (3 skips by design); riscv-arch-test 3.10.0 63 of 63 |
| 4 | Lockstep with Spike | make lockstep | Done: 74 of 75 programs match per instruction (22,104 instructions), 1 known spec difference; 72 of 73 (before late_addr.S and mstatus.S) also with caches off and with 50 % AXI stalls |
| 5 | Constrained-random programs | make random, make riscvdv | Done: 1,000 of 1,000 programs match Spike (409,709 instructions) with the AXI slave stalling 40 % of the time; also 1,000 of 1,000 on the core before the caches. riscv-dv (pygen): 44 of 60 generated programs valid, all pass in make uvm |
| 6 | UVM and coverage | make uvm | Done on free tools (pyuvm, cocotb, Verilator): 419 of 422 programs pass, 182,442 instructions compared with Spike, 0 failures (3 known by design); functional coverage 100 % of 756 bins, 2 waived |
| 7 | Formal | make formal, make sva, make equiv | riscv-formal: 57 of 57 checks pass, 56 at depth 20 and reg at depth 15. Memory system: AXI master, D-cache and I-cache proved for every reachable state. Equivalence with ultraembedded's riscv_core: 10 of 10 template miters pass, 10 of 10 negative controls fail |
| 8 | Mutation testing | make negctl, scripts/formal_mutants.py, make mutation | 18 of 18 hand-made mutants killed by simulation; 16 of 18 by the proofs (the 2 survivors are outside the proofs on purpose). Scripted campaign on the week-7 RTL: 93 of 100 random single-operator mutants killed; the 7 survivors are all analysed (3 equivalent, 4 performance only). On the week-5 RTL: 89 of 100 |
| 9 | Gate-level simulation | make gl, make gl-compliance | Done on the routed sky130hd netlist (512-byte caches): riscv-tests, directed and hw tests 75 of 75 (3 skips by design); riscv-arch-test 63 of 63, signatures match Spike. LVS ties this netlist to the GDS (docs/physical_design.md). The clock-gated low-power netlists (cg, lp3): 75 of 75 and CoreMark with the same cycle count |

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
| memsys.S | lines that share a cache index (2 KB and 4 KB apart); a store miss next to a cached line; two bursts of 16 back-to-back stores to uncached lines, read back by refill; 16 back-to-back stores to cached lines, so stores hit with the write buffer full |
| counters.S | minstret counts retired instructions, not stall cycles (load-use case); mcycle advances; mcountinhibit CY and IR stop each counter; only legal bits stick; a CSR write to minstret |
| trap.S | trap inside a load-use stall; younger instruction squashed; older store completes; DIV then illegal; misaligned jump target (mtval); misaligned store (no write); missing and read-only CSRs; mepc/mtval values |
| late_addr.S | late results (load, MUL, DIV, CSR read) used directly or one instruction later as a load address, a store address and a JALR target; MUL family on INT_MIN x -1; WFI |
| mstatus.S | MIE and MPIE through a trap and MRET, from MIE = 1 and from MIE = 0, read inside the handler; MPP reads 11 |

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
directed tests and riscv-tests: 74 of 75 match (22,104 instructions) in the
system configuration; before late_addr.S and mstatus.S were added, 72 of 73
also matched without caches and with the AXI slave stalling half the time
(make uvm also compares both new tests with Spike, each in one of its
configurations and stall rates). rv32mi-p-breakpoint differs because Spike
keeps tselect. Mutants diverge from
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

### riscv-dv (make riscvdv)

riscv-dv's Python generator (pygen, commit f557b89 in ~/riscv-tools) writes
a second, independent stream of random programs. verif/riscv-dv/rv32im holds
the core's setting (RV32IM, machine mode, no mcounteren, no misaligned
accesses, no interrupts) and a testlist of six of riscv-dv's own tests
(arithmetic with numeric corners, random instructions with load/store,
hazard and jump streams, jump stress, random jumps, memory stress,
non-compressed). scripts/riscvdv_gen.py generates DV_SEEDS seeds of each,
assembles them with riscv-dv's linker script and runs each on Spike before
it is used. Current result: 44 of 60 generated programs valid; all 44 pass
in make uvm (Layer 6).

pygen at this commit has bugs of its own (bug_log.md #18, #19). Tests or
streams it cannot generate are left out of the testlist and noted there
(sub-programs, the loop stream, the illegal-instruction and EBREAK tests;
gen_random.py and the directed tests cover the same behaviour). Its load/store
streams no longer keep the base register away from registers that other
instructions overwrite, so some programs load or store outside memory. On
Spike that is an access fault; this core ignores bus errors by design. Such a
program is not valid on this platform, so it is rejected and listed with the
reason (results/riscvdv_rejected.txt: 16 of 60, all access faults).

## Layer 6: pyuvm testbench and functional coverage (make uvm)

The UVM layer runs on free tools: pyuvm (UVM in Python) on cocotb 2.1 with
Verilator 5.046, cocotb-coverage for the functional coverage
(scripts/install_tools.sh; cocotb 2 needs Verilator 5.036 or later, so this
Verilator is built next to the system one, which the rest of the flow keeps).

    verif/uvm/uvm_top.sv        rv_top, plus internal pipeline, predictor and
                                cache events brought out as one vector
    verif/uvm/rv_uvm/
      axi_agent.py              AXI4-Lite slave agent: responder with random
                                stalls (same behaviour as tb_top's slave),
                                master-side protocol checks, monitor port
      monitors.py               RVFI monitor (one item per retired instruction)
                                and the per-cycle event patterns
      scoreboard.py             every retired instruction against Spike's
                                commit log, plus tb_top's RVFI checks (shadow
                                register file, PC continuity, x0)
      coverage.py, waivers.py   the coverage model and its waivers
      env.py, test.py           environment; the test runs a list of programs
                                back to back, with a reset between them
    scripts/uvm_run.py          builds programs, Spike logs and one simulator
                                per configuration, runs shards in parallel,
                                merges results and coverage

Everything is sampled at the falling clock edge, when the design's values
for the next rising edge are stable. make uvm deals the programs over three
configurations (predictor on and off with 2 KB caches, 64-byte caches) and
three AXI stall rates (0, 30 and 60 %): the directed, hw and riscv-tests
programs, 300 random programs (seeds 1001-1300, not those of make random)
and the valid riscv-dv programs.

Result (results/uvm_report.txt): 419 of 422 programs pass, 182,442
instructions compared with Spike, 0 failures; the 3 others are the riscv-tests
that cannot pass by design (Layer 3), reported as KNOWN.

Before the result was trusted, six of the negative-control mutants (Layer 8)
were run through this testbench: forwarding priority, a store not killed by
a trap, x0 writable, the D-cache tag check, a read overtaking the write
buffer and FENCE.I not flushing the I-cache. All six fail it, through the
Spike comparison, the RVFI checks and the tests' own exit codes.

### Coverage model

| Group | Bins | What |
| --- | --- | --- |
| rv.insn | 153 | every RV32IM, Zicsr, Zifencei and system instruction retired; every register as rd, rs1 and rs2 |
| rv.alu | 187 | each of the 19 ALU ops x operand a (zero, positive, negative) x operand b (shifts: no negative amount) |
| rv.md | 144 | each MUL/DIV op x a (zero, positive, negative, INT_MIN) x b (zero, positive, negative, -1) |
| rv.br | 38 | each branch x taken x forward/backward; JAL and JALR with and without a link |
| rv.mem | 37 | each load/store x byte offset (aligned); RAM, scratch register and console accesses |
| rv.trap | 21 | each exception cause; illegal from decode, a missing CSR, a read-only CSR write; each misaligned access |
| rv.csr | 53 | each CSR group x read and write |
| rv.haz | 73 | read-after-write: producer (ALU, load, MUL, DIV, CSR) x consumer (ALU, branch, load address, store address, store data, JALR target) x distance 1 or 2 |
| rv.uarch | 38 | load-use and divide stalls, memory freeze, mispredict and trap redirects, FENCE.I, the four forwarding paths and their pairs, cache hits, misses, uncached loads, stores entering and blocked by a full write buffer, write-buffer occupancy 0-4, load misses at each occupancy, each predictor outcome |
| rv.axi | 14 | read and write latency (4 ranges), reads and writes in flight together, error responses |

Instruction-level groups are sampled for every retired instruction, the
event groups once per distinct event pattern of each program, the AXI group
per completed transaction.

Closure: random stimulus (gen_random.py and riscv-dv) and the existing tests
reached 94.7 % (718 of 758). The holes were late results used as addresses
and JALR targets, several CSRs, MUL with INT_MIN x -1, WFI, the console and
bus errors. Two new tests close them: tests/directed/late_addr.S (also in
lockstep) and tests/hw/sysregs.S. Two AXI bins are waived (Coverage waivers
below). Result (results/coverage_report.txt): 100 % of 756 bins. Some of the
closing bins are hit by a single directed case (results/coverage_report.txt
gives every count through the database); coverage measures what was
exercised, while the scoreboard and the checks decide whether it was right.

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
| hpm.S | mhpmevent ids and ignored writes, unimplemented counters read 0, counter writes, mcountinhibit bits 3-31 read 0, exact branch count of a loop, mispredictions within bounds, a JAL counts, D-cache miss counter; a write to one counter (low or high half) leaves the others |
| mmio.S | uncached scratch register at 0x1000_0010: load after store, six stores then a load (write buffer ordering), load-use on an uncached load, byte and halfword lanes, cached and uncached traffic in program order |
| sysregs.S | mip reads 0 and ignores writes; mstatush reads 0; mcause and mtval hold any value; a write to cycle is illegal; a console store; bus errors ignored (a store to a hole is dropped, a load returns the slave's data, no trap) |

## Testbench checks on every retired instruction

tb/tb_top.sv keeps a shadow register file built from the RVFI trace and stops
the run if:

- a reported source operand differs from the architectural register value;
- a retired PC is not the previous instruction's next PC;
- x0 is reported as written with a nonzero value.

These checks were added after a negative control showed that stale operand
values in the retire trace were otherwise invisible (see bug_log.md).

## Layer 7: formal

Two sets of proofs, both with SymbiYosys (scripts/install_tools.sh installs
it with yices and riscv-formal into ~/riscv-tools).

### riscv-formal on the core (make formal)

verif/formal/wrapper.sv puts rv_core, the core alone, into riscv-formal.
Every value the core reads from outside is free in every cycle: instruction
words, load data, both memories' wait states and the cache-miss events. So the
checks hold for any program, any memory contents and any stall pattern.
verif/formal/checks.cfg lists the checks.

| Check | Proves, for the instruction retiring in the check cycle |
| --- | --- |
| insn_* (37, rv32im) | result, destination, next PC, memory address, data and byte lanes match riscv-formal's model of that instruction, and it traps exactly when the model does |
| reg | each source operand reported on RVFI is the value last written to that register |
| pc_fwd, pc_bwd | each instruction's PC is the previous one's next PC |
| unique, causal, causal_mem | no instruction retires twice; nothing retires before what it depends on; a store is visible to the loads after it |
| ill | an all-zero instruction traps without side effects |
| liveness, hang | with memories that stall at most 2 cycles in a row, the next instruction always retires |
| bus_imem | each instruction retires with the word memory holds at its PC (fetch channel of the wrapper) |
| bus_dmem | memory traffic matches the retired instructions: every load reads what the older retired stores wrote, so no store from an instruction that never retires reaches memory |
| cover | each kind of instruction, a trap and a trap-handler entry can retire within the depth (no vacuous pass) |

Simplifications, each sound for what it is used for:

- RISCV_FORMAL_ALTOPS: the multiplier and divider return riscv-formal's
  stand-in formulas (e.g. (a + b) ^ constant) instead of the product or
  quotient, and the divider runs 4 iterations instead of 32. The proofs cover
  everything around them (operand capture and forwarding, the stalls, kill
  and write-back); the arithmetic itself is checked by tb/unit/tb_muldiv.
- RV_FORMAL_FREE_PRED: the branch predictor's output is free every cycle. The
  proofs therefore hold for any prediction, a superset of what the BTB and
  BHT can produce, and their 4,000 bits of state leave the model.
- riscv-formal's blackbox option: every check except reg reads free values
  from the register file (verif/formal/regfile_blackbox.v), and the
  consistency checks see a free ALU result (alu_blackbox.v). Instruction
  checks prove the computation on the reported operands; reg proves the
  operands are the values last written; the consistency checks are about
  where values go, so they must hold for any ALU result.
- Solver: ABC's bmc3 (bit-level BMC). smtbmc with yices did not finish
  insn_add in 20 minutes; bmc3 takes about 30 seconds. ABC has no cover mode,
  so the cover check uses smtbmc with yices.
- Depth 20 cycles from reset (liveness and hang 40). The first instruction
  retires in cycle 5 and a divide by cycle 11, so 20 cycles leave a dozen
  older instructions in flight or retired before the one checked.

Result (results/formal_report.txt): every check passes at depth 20 except
reg, which passes at depth 15 after 5 hours and had not finished at depth 20
after 7. All of its cost is the final SAT call: the property is asserted only
in the check cycle, so the earlier frames are free, and each extra cycle adds
a whole pipeline's worth of register traffic to that call. bus_dmem is the
next slowest: 10 hours at depth 20 with the free ALU (6 hours with the real
one). The reg run had the real ALU in the model rather than the free one (it
started before that option was added); either proof holds for the design.
Neither check is vacuous: reg kills the
five forwarding, stall and bypass mutants and bus_dmem kills
store_not_killed_by_trap, each within 10 minutes at depth 15 (Layer 8).

What the core checks do not cover: CSR values (the RVFI port has no CSR
signals yet, so the csrw and csrc checks are not run; traps are covered only
as far as the next PC and trap flag go), the multiply and divide arithmetic
(ALTOPS; tb/unit/tb_muldiv), and the caches (rv_core alone; make sva).

### Memory-system properties (make sva)

verif/formal/sva holds a harness per block. The properties are clocked
immediate assertions with $past, the SVA subset open-source Yosys reads. All
inputs of the block are free; what the rest of the system guarantees is
stated as assumptions (for the caches: the core's request contract, and no
read completing while a store is buffered, which the AXI master proof shows).
Every proof is unbounded: it holds in every reachable state.

| Block | Properties | Method |
| --- | --- | --- |
| rv_axi_master | AxVALID/WVALID held with stable payload until READY; no VALID in reset; one read and one write outstanding at most; a read address goes out only when no write is in flight and the write buffer is empty; responses go to the port that asked, with the bus data; progress with a slave that never stalls more than 3 cycles | ABC PDR |
| rv_dcache | for one symbolic word address A: every load of A returns A's value in program order, whether it hits, refills or is uncached, after any mix of stores, evictions and buffered writes; bus requests stable until acknowledged; no store lost, duplicated or overflowing the buffer | k-induction, 4-line and 2 KB |
| rv_icache | the FENCE.I contract for one symbolic address A: while A's memory value has not changed since the last FENCE.I, every fetch of A returns it; refills read the missing line's 4 words in order, with a stable address | k-induction, 4-line and 2 KB |

How the cache proofs are unbounded: PDR did not converge on the D-cache data
property in 20 minutes, so the caches carry their data model and helper
invariants themselves (an `ifdef RV_DCACHE_FORMAL` / `RV_ICACHE_FORMAL` block
at the end of each file: where A's value must be in the line, the refill
buffer and the write buffer). With them the property is 4-inductive, and the
proof takes under two minutes even for the 2 KB caches. The model has to be
in the RTL file because open-source Yosys cannot read a submodule's internals
from a separate harness. The first induction attempts failed twice on
unreachable states (a valid line tagged with an uncached address, the
uncached-load state with a cacheable address); each failure added one
invariant, not a design change.

Not proved: progress for the caches (a request is eventually served). PDR
did not converge on it either; it is covered by the AXI master's progress
proof, riscv-formal's liveness check on the core, and every simulation run
with random bus stalls.

Each harness was checked against planted bugs before its pass was trusted
(results/formal_mutants.txt).

### Equivalence with ultraembedded's riscv_core (make equiv)

The template miters of riscv-equivalence-checking (formal/gen_templates.py),
adapted in verif/equiv/gen_miters.py: this core and ultraembedded's RV32IM
riscv_core (third_party, pinned commit, fetched by scripts/fetch_deps.sh) run
the same short program from reset, each with its own one-cycle memories. The
program's constants, registers and opcodes are symbolic, and each core's first
full-word store to address 0 is captured. The miter asserts that after the
cycle budget both cores have stored and the two values are equal. ABC's bmc3
proves it for every value of the symbolic inputs (bounded: within the budget,
which is long enough for the whole program). Each template also runs as a
negative control (the values must differ by one), which has to fail; it fails
exactly at the check cycle, so the miter reaches both stores and is not
vacuous.

| Template | Program (everything that varies is symbolic) |
| --- | --- |
| LU | store, load, then use of the loaded value after 0-2 nops (load-use) |
| X0 | a write to x0, then x0 read after 0-2 nops |
| RF | two register writes, a store, then an add of both after 0-4 nops; any registers, possibly the same |
| ALU_R | all ten R-type ALU ops on full 32-bit operands, after 0-2 nops |
| ALU_I | all nine I-type ALU ops (shifts included) on a full 32-bit operand with any immediate |
| BR | all six branches on full 32-bit operands, taken or not, after 0-2 nops |
| LS | a word store, then a byte, half or word store at any aligned offset, then any load (signed or not) at any aligned offset |
| JMP | JAL and JALR link values, and a JALR through a register just written (0-2 nops) |
| MD | all eight MUL/DIV ops on operands in [-8, 7], after 0-2 nops |
| MD_CORNER | all eight MUL/DIV ops on corner operands: 0, 1, -1, 2, INT_MIN, INT_MAX, 0x55555555 (x/0 and INT_MIN/-1 included) |

The first three are riscv-equivalence-checking's templates unchanged; the
others are new.

Result (results/equiv_report.txt): 10 of 10 miters pass and 10 of 10
negative controls fail; the slowest is RF (17 minutes, symbolic register
numbers in both register files), the rest take 1 to 4 minutes, the MUL/DIV
ones included (130 cycles each). Planted bugs in this core, run through the
miters (equiv_run.py --rtl): no_load_use_stall fails LU and
fwd_priority_swapped fails ALU_R, each at the check cycle.
x0_write_enabled passes X0, correctly: the register file ignores writes to
x0 and the forwarding mux never forwards it, so no program can see the
mutant; only the RVFI trace reports the write, which the RVFI checks of the
simulation and riscv-formal catch. The proofs are of equivalence, not of correctness: two cores
that agree on a wrong result would pass. Correctness is riscv-formal's job
(above), and the two methods meet in the middle: an independent design
agreeing on every symbolic case of a template.

## Layer 8: negative controls

scripts/negative_controls.py applies one hand-made bug at a time to a copy of
the RTL, rebuilds, and runs all directed tests and riscv-tests. A mutant is
killed when at least one test fails. Current result: 18 of 18 killed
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

The same 18 mutants also go through the proofs (scripts/formal_mutants.py,
results/formal_mutants.txt): 16 of 18 are killed. The forwarding, stall and
bypass mutants fail the reg check; the shadow and misprediction mutants fail
pc_fwd; a store not killed by a trap fails bus_dmem; x0_write_enabled fails
the instruction checks; every cache and bus mutant fails its block's proof.
The two survivors are outside what the proofs model on purpose:
div_by_zero_sign (ALTOPS replaces the divider's arithmetic) and mepc_off_by_4
(no CSR checks). Simulation kills both.

Predictor mutants that only cost cycles (a wrong counter update, a BTB that
never hits) are not functional bugs, because EX repairs every wrong
prediction, so no functional test can kill them. They show up as a worse CPI
in make perf, which has no pass/fail threshold yet.

### Scripted campaign (make mutation)

The hand-made mutants above were chosen by someone who knew where the bugs
would be. scripts/mutation_campaign.py instead mutates the RTL blindly, one
operator or constant per mutant, with the classic operators (AOR + and -,
ROR == and !=, LCR && and ||, BOR & and |, UOI dropping ! or ~, CST 1'b0 and
1'b1; the set riscv-equivalence-checking used). The sites are every match in
rtl/ outside declarations and outside the formal-only code: 485. A fixed
seed (2026) samples 100, plus an unmutated copy that must pass. Each mutant
goes through the self-checking tests (directed, hw, riscv-tests), the unit
testbench of its block if it has one, and Spike lockstep on 30 random
programs with 30 % AXI stalls, stopping at the first failure.

Result (results/mutation_report.txt): 89 of 100 killed, 82 by the
self-checking tests, 4 by a unit testbench, 3 only by lockstep. Every one of
the 11 survivors was analysed, and the report gives the reason for each:

| Survivors | Why they cannot be killed |
| --- | --- |
| 6 equivalent | four reset values that are overwritten before anything reads them (AXI w_pend, m_mispredict, e_exc_in, w_trap); ctrl.csr_rd, a decoder field nothing reads; RREADY raised a cycle late (the slave holds RVALID and RDATA until RREADY, so the data is the same) |
| 4 performance only | the BHT counter update (twice), a prediction without a BTB hit, predictor updates from instructions that do not leave EX: EX checks every prediction |
| 1 not observable | mstatus.MIE reset to 1: every program enters through MRET, which loads MIE from MPIE (0), and the core takes no interrupts |

So every mutant that changes what a program can observe is killed. The first
run left 17 survivors; analysing them found four real gaps, each closed:

- two decoder mutants that let illegal encodings through (funct7 0x20 with the
  wrong funct3, branch funct3 010/011): tb_decoder catches them, but the
  campaign did not run the unit tests yet. It does now.
- trap entry not clearing MIE: no handler read mstatus. New directed test
  mstatus.S (MIE/MPIE through traps and MRET, also in lockstep).
- a write to one performance counter writing all four: hpm.S read back only
  the written counter. It now checks that the others keep their values.

Week 7 changed rv_mul and rv_core, so the campaign ran again on the new RTL.
The sites moved (489 now), so the same seed drew a different 100. Result
(results/mutation_report.txt): 93 of 100 killed, 87 by the self-checking
tests, 4 by a unit testbench, 2 only by lockstep. The 7 survivors: 3
equivalent (the reset value of m_exc_in, read only with m_valid; the I-cache
fill buffer also written in cycles without an acknowledge, where the last
write to each word is still the acknowledged one; the dead field
ctrl.csr_rd) and 4 performance only (the BHT counter update twice, a BTB
lookup that ignores its valid bit or tag, a divider acknowledged during a
freeze, which restarts the same divide). Its first run found one more real
gap: two D-cache mutants dropped a store that hit a cached line while the
write buffer was full, and no test stored to cached lines fast enough to
see it. memsys.S case 10 (16 back-to-back stores to cached lines) now kills
both.

## Layer 9: gate-level simulation (make gl, make gl-compliance)

The routed netlist from place and route (6_final.v, the one LVS matches
against the GDS) runs in tb/tb_top.sv built with -DGATE_LEVEL: rv_chip in
place of rv_top, every sky130hd cell as a zero-delay functional model that
Yosys writes from the Liberty file. Timing is signed off by static timing
analysis, not here; this layer checks that synthesis, buffering, clock-tree
insertion and the repair steps kept the function.

- The netlist has no RVFI port, so the testbench takes the end of a test from
  the tohost write on the AXI bus and console output from bus writes. The
  RVFI-based checks (shadow register file, lockstep) do not run.
- The clock-gating cells (dlclkp, sdlclkp) are the one cell family without
  a Liberty function; tb/gl_icg_sky130hd.v models them (the enable through
  a latch that is open while the clock is low, ANDed with the clock), so the
  clock-gated low-power netlists run too: cg and lp3 pass the same 75 tests
  and CoreMark with the same timed cycle count.
- The synthesis netlist passed the same 75 before place and route.
- make gl-coremark runs CoreMark (10 iterations, about 5.5 million cycles)
  on the netlist. CoreMark checks its own list, matrix and state CRCs
  against reference values; scripts/coremark_run.py also requires the run to
  end without a trap. The timed cycle count matches the RTL exactly
  (5,458,226), so the netlist is cycle-equivalent on this workload too.

## Coverage waivers (so far)

- rv.axi.overlap read_during_write: impossible by design. The AXI master
  starts a read only when the write side is idle and the write buffer is
  empty; make sva proves it for every reachable state.
- rv.axi.overlap write_during_read: unreachable in the system. Every read
  stalls the pipeline: a D-cache read is the one D-cache request in flight,
  and the I-cache registers a miss before it requests, so a store from the
  same cycle is already in the write buffer and the read waits for it. The
  master on its own allows it, and its proof covers any request timing.
- rv_div kill while busy: unreachable in the pipeline. Once a divide has
  started, every older instruction has left MEM, so nothing older can trap and
  flush it. The kill input only matters in the start cycle (div_start is gated
  by the trap redirect). The unit test still checks kill.
