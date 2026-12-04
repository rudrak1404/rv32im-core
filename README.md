# RV32IM pipelined core

A 5-stage in-order RV32IM + Zicsr + Zifencei core in SystemVerilog, machine
mode only, with full forwarding, precise exceptions, a branch predictor
(BTB + BHT), instruction and data caches, an AXI4-Lite master port,
performance counters and an RVFI retire port. The specification is in
docs/spec.md and the verification plan in docs/verification_plan.md.

## Status (2026-12-03)

Unless a row says otherwise, results are for the system configuration: core,
2 KB I-cache, 2 KB D-cache and AXI4-Lite, with the branch predictor on.

| Area | State |
| --- | --- |
| RTL: pipeline, M extension, CSRs, traps, RVFI | Done, Verilator lint clean with -Wall |
| Branch predictor, I-cache, D-cache + write buffer, AXI4-Lite master, performance counters | Done (week 3) |
| Unit tests (ALU, branch, decoder, MUL, DIV, register file) | 4 of 4 pass, 771,941 checks |
| Directed tests (hazards, traps, counters, memory system, late results as addresses, mstatus) | 9 of 9 programs pass |
| Core-specific tests (performance counters, uncached I/O, CSR and bus-error behaviour) | 3 of 3 pass |
| riscv-tests rv32ui / rv32um / rv32mi | 63 of 66 pass; 3 cannot pass by design (see below) |
| riscv-arch-test 3.10.0 through RISCOF (I, M, Zifencei, privilege) | 63 of 63 pass, signatures match Spike |
| Lockstep with Spike (directed + riscv-tests) | 74 of 75 match per instruction; 1 known spec difference (tselect) |
| Random programs vs Spike, AXI slave stalling 40 % of the time | 1,000 of 1,000 match, 409,709 instructions, 0 mismatches |
| UVM testbench (pyuvm on cocotb + Verilator; make uvm): directed, riscv-tests, 300 random and 44 riscv-dv programs over 3 configurations and 3 AXI stall rates | 419 of 422 programs pass, 182,442 instructions compared with Spike, 0 failures (the 3 others are the riscv-tests above) |
| Functional coverage (cocotb-coverage, 758 bins) | 100 % of 756 bins; 2 bins waived as unreachable (docs/verification_plan.md) |
| Other configurations: no caches, no predictor, 64-byte caches, AXI stalls of 30-80 % | riscv-tests, directed and core-specific tests all pass in each |
| Negative controls (injected bugs) | 18 of 18 caught (10 pipeline, 8 predictor/cache/bus) |
| Performance (tests/perf/loop_sum.S) | CPI 1.61 without the predictor, 1.21 with it (25 % fewer cycles); the caches add about 1 % |
| CoreMark (EEMBC, 2K performance run, 10 iterations, GCC 14.2 -O2; make coremark). Not a certified score: a simulation is far shorter than the 10 s CoreMark asks for | 2.62 CoreMark/MHz with 2 KB caches (2.23 without the predictor: the predictor adds 17 %); 1.83 with the 512-byte caches of the layout (1.56 without the predictor). List, matrix and state CRCs match CoreMark's reference values in every run |
| Formal: riscv-formal on the core (make formal) | 57 of 57 checks pass (results/formal_report.txt): all 37 instructions, PC continuity, uniqueness, causality, illegal instruction, liveness, hang, both bus checks and cover at depth 20, and the register check at depth 15 (5 hours; at depth 20 it has not finished in 7 hours). After week 7 changed the multiplier, its four checks were rerun and pass |
| Formal: memory system (make sva) | Proved for every reachable state: the AXI4-Lite master keeps the AXI rules and never reads while a store is in flight or buffered; the D-cache returns every load's program-order value; the I-cache keeps the FENCE.I contract (both caches at 4 lines and at 2 KB) |
| Planted bugs against the proofs | 16 of 18 caught (results/formal_mutants.txt); the 2 survivors are outside the proofs on purpose (divider arithmetic, CSR values) and simulation catches them |
| Equivalence with ultraembedded's riscv_core (make equiv) | 10 of 10 template miters pass: ALU, branches, loads/stores, jumps, MUL/DIV with corner operands, register file, forwarding, x0, for every value of their symbolic inputs; all 10 negative controls fail as they must |
| Scripted mutation campaign (make mutation) | 93 of 100 random single-operator mutants killed; all 7 survivors analysed: 3 equivalent, 4 performance only (results/mutation_report.txt). The campaign found a real test gap (a store hitting a cached line with the write buffer full), closed by a new memsys case |
| Generic synthesis (sv2v + Yosys, no cell library) | Core: 35,956 cells, about 6,900 flip-flops. With caches: 116,221 cells, about 46,000 flip-flops (cache arrays in flip-flops) |
| Place and route on sky130hd (OpenROAD-flow-scripts; make pnr), 512-byte caches | Closed at 10 ns (100 MHz), typical corner: setup slack +0.258 ns, hold +0.453 ns, 0 slew, capacitance and fanout violations; 45,675 cells, 1.86 mm^2 die; KLayout DRC 0 violations, LVS netlists match (docs/physical_design.md) |
| Comparison on asap7 (predictive 7 nm, not manufacturable; make pnr PLATFORM=asap7) | Closed at 1 GHz, typical corner: setup slack +36.7 ps, hold +28.3 ps, 0 slew, capacitance and fanout violations; 13,530 um^2 of cells (1/63 of sky130hd), 0.034 mm^2 die, 1/28 of the energy per cycle at default activity |
| Gate-level simulation of the routed netlist (make gl, make gl-compliance, make gl-coremark) | riscv-tests, directed and hw tests 75 of 75 pass (3 skipped by design); riscv-arch-test 63 of 63, signatures match Spike; CoreMark passes its CRC checks with the same timed cycle count as the RTL (5,458,226 cycles, 1.83 CoreMark/MHz) |
| Power running CoreMark (switching activity from gate-level simulation of the routed netlist; make gl-power) | Baseline layout 151.8 mW at 100 MHz, 94 % of it the clock |
| Low power (week 7: clock gating inferred in synthesis outside the core, multiplier operand isolation, clock tree without sink clustering; docs/low_power.md) | 64.65 mW running CoreMark, 57 % less than the baseline, at the same 10 ns and cycle count; setup and hold met, 0 slew, capacitance and fanout violations, KLayout DRC 0 violations, LVS netlists match; 11 % less cell area. A control layout with the same clock tree and no gating uses 176.1 mW, so the saving is the gating's. The gated netlist passes make gl (75 of 75) and CoreMark; the changed RTL passes the simulation checks above, the equivalence miters and the multiply proofs again |

The three riscv-tests that do not pass test features this core leaves out on
purpose: misaligned access in hardware (ma_data), PMP (pmpaddr) and debug
triggers (breakpoint). They still run and are reported as SKIP with the reason.

On the riscv-tests and directed tests the predictor costs about 2 % instead
(CPI 1.327 against 1.302, both without caches): they are full of two-iteration
loops, which a bimodal predictor gets wrong on the way out. On CoreMark it
pays off: 2.23 to 2.62 CoreMark/MHz with 2 KB caches.

## Running

From the repository root, in Linux or WSL:

    bash scripts/fetch_deps.sh     # riscv-tests, ultraembedded riscv, CoreMark (pinned)
    bash scripts/install_tools.sh  # Spike, RISCOF, formal and UVM tools into ~/riscv-tools
    make all                       # lint, unit, isa, directed, hw, CoreMark, then the headline numbers
    make negctl                    # inject 18 bugs, check that each is caught
    make lockstep                  # directed + riscv-tests compared with Spike
    make random SEEDS=1000         # random programs compared with Spike
    make compliance                # riscv-arch-test through RISCOF
    make perf                      # tests/perf in the four configurations
    make formal                    # riscv-formal on the core (57 checks, hours)
    make sva                       # memory-system proofs (minutes)
    python3 scripts/formal_mutants.py --work /tmp/fm --report results/formal_mutants.txt
    make riscvdv DV_SEEDS=10       # riscv-dv programs, validated on Spike
    make uvm                       # UVM testbench + functional coverage (about 4 min)
    make mutation MUTANTS=100      # scripted mutation campaign (about an hour)
    make equiv                     # equivalence miters against ultraembedded
    make pnr                       # place and route on sky130hd (about an hour)
    make pnr PNR_TARGET=drc        # KLayout DRC on the final GDS (also lvs)
    make pnr PLATFORM=asap7        # the asap7 comparison
    make gl                        # gate-level simulation of the routed netlist
    make gl-compliance             # riscv-arch-test on the routed netlist
    make coremark ICACHE=512 DCACHE=512   # CoreMark on the RTL (seconds)
    make gl-coremark               # CoreMark on the routed netlist
    make gl-power POWER_TAG=baseline   # power from CoreMark's switching activity
    make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp3   # low-power layout
    make gl gl-power PNR_VARIANT=lp3 POWER_TAG=lp3           # and its checks

make all needs only Verilator, the RISC-V GCC and Python (no Spike), takes a
few minutes, and ends with a summary: what it just ran (riscv-tests,
directed and hw tests, CoreMark with the default 2 KB caches), then the
headline line of every other report in results/ with the command that
reruns it (make summary prints only that). docs/report/report.pdf is the
project report (docs/report/report.tex; pdflatex, run twice).

The tools go to ~/riscv-tools (about 300 MB, plus a few apt packages:
device-tree-compiler, and what building Verilator needs). bash
~/riscv-tools/uninstall.sh removes all of it; bash ~/riscv-tools/uninstall.sh
week5 removes only the UVM tools (Verilator 5.046, the Python environment,
riscv-dv) and the packages installed to build them; bash
~/riscv-tools/uninstall.sh week6 removes only the physical-design tools (the
ORFS Docker images, about 7 GB, and Docker itself if the script installed it).
Place and route needs Docker and about 11 GB of memory for detailed routing
and DRC; run one flow at a time.

make formal FORMAL_CHECKS="insn_add_ch0 reg_ch0" runs only the named checks.
The four divide checks take 30 to 60 minutes each, PC continuity and the
fetch-bus check 13 to 22 minutes, the rest about 2 minutes or less: about an
hour in all with FORMAL_JOBS=6, not counting the register check (5 hours at
depth 15) and the data-bus check (10 hours).

Configuration, on any target:

    make isa CACHED=0                       # core with one-cycle memories
    make isa BPRED=0                        # no branch predictor
    make isa ICACHE=64 DCACHE=64            # 4-line caches
    make isa SIMARGS="+axi_stall=50 +axi_seed=3"   # AXI slave stalls half the time
    make isa RESULTS=/tmp/run1              # reports somewhere else

Individual targets: make lint, make unit, make isa, make directed, make hw,
make sim, make check-spike, make synth-smoke (SYNTH_TOP=rv_top for the
system). Reports are written to results/. Build output goes to ~/rv32im_build
when the repository sits on a Windows drive (to keep it out of OneDrive),
otherwise to build/; each configuration gets its own simulator directory.

Running one program by hand:

    make sim
    ~/rv32im_build/sim-c1b1i2048d2048/Vtb_top +hex=<image.hex> +tohost=<address> \
        +trace=run.trace +vcd=run.vcd

The trace uses Spike's --log-commits format; scripts/lockstep.py compares it
with Spike.

## Tools

Installed and used: Verilator 5.032, riscv64-unknown-elf-gcc 14.2 (rv32im
multilib), Python 3, sv2v 0.0.13, Yosys 0.52 (with ABC), Icarus Verilog 12,
and in ~/riscv-tools: Spike (commit
7df94dc), RISCOF 1.25.3, riscv-arch-test 3.10.0, SymbiYosys 0.52, yices 2.8.0,
riscv-formal (commit c992aa6), Verilator 5.046 for cocotb, cocotb 2.1, pyuvm
5.0, cocotb-coverage 2.0 and riscv-dv (commit f557b89, pygen, with the
patches listed in scripts/install_tools.sh).

Physical design runs in Docker: OpenROAD-flow-scripts from its official image
(openroad/orfs:26Q4-626-g58710a4b3: OpenROAD, Yosys 0.68, the sky130hd and
asap7 platforms) with KLayout 0.30 added for GDS, DRC and LVS. Gate-level
simulation uses Verilator 5.032 with cell models that Yosys writes from the
sky130hd Liberty file.

## Layout

    rtl/core/        the core (one module per file; files.f lists all RTL in order)
    rtl/mem/         I-cache, D-cache with write buffer, AXI4-Lite master
    rtl/rv_top.sv    core + memory system
    tb/tb_top.sv     system testbench: AXI memory or TCMs, tohost, console, RVFI checks
    tb/unit/         block-level testbenches
    tests/directed/  directed tests (assembly), also run in lockstep with Spike
    tests/hw/        tests of core-specific features (not on Spike)
    tests/perf/      performance workloads
    pnr/             physical-design top (rv_chip.sv), ORFS config and constraints per platform
    scripts/         test runners, lockstep, negative controls, setup
    verif/riscof/    RISCOF plugins (this core and Spike)
    verif/formal/    riscv-formal wrapper and checks; sva/ memory-system proofs
    verif/uvm/       pyuvm testbench (uvm_top.sv, rv_uvm/: agents, scoreboard, coverage)
    verif/riscv-dv/  riscv-dv core setting and testlist for this core
    verif/equiv/     equivalence miter templates (this core vs ultraembedded)
    docs/            spec, verification plan, physical design, bug log, timing log
    results/         reports from the last run
