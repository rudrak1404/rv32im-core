# RV32IM pipelined core

A 5-stage in-order RV32IM + Zicsr + Zifencei core in SystemVerilog, machine
mode only, with full forwarding, precise exceptions, a branch predictor
(BTB + BHT), instruction and data caches, an AXI4-Lite master port,
performance counters and an RVFI retire port. The specification is in
docs/spec.md and the verification plan in docs/verification_plan.md.

## Status (2026-12-02)

Unless a row says otherwise, results are for the system configuration: core,
2 KB I-cache, 2 KB D-cache and AXI4-Lite, with the branch predictor on.

| Area | State |
| --- | --- |
| RTL: pipeline, M extension, CSRs, traps, RVFI | Done, Verilator lint clean with -Wall |
| Branch predictor, I-cache, D-cache + write buffer, AXI4-Lite master, performance counters | Done (week 3) |
| Unit tests (ALU, branch, decoder, MUL, DIV, register file) | 4 of 4 pass, 771,941 checks |
| Directed tests (hazards, traps, counters, memory system) | 7 of 7 programs pass |
| Core-specific tests (performance counters, uncached I/O) | 2 of 2 pass |
| riscv-tests rv32ui / rv32um / rv32mi | 63 of 66 pass; 3 cannot pass by design (see below) |
| riscv-arch-test 3.10.0 through RISCOF (I, M, Zifencei, privilege) | 63 of 63 pass, signatures match Spike |
| Lockstep with Spike (directed + riscv-tests) | 72 of 73 match per instruction; 1 known spec difference (tselect) |
| Random programs vs Spike, AXI slave stalling 40 % of the time | 1,000 of 1,000 match, 409,709 instructions, 0 mismatches |
| Other configurations: no caches, no predictor, 64-byte caches, AXI stalls of 30-80 % | riscv-tests, directed and core-specific tests all pass in each |
| Negative controls (injected bugs) | 18 of 18 caught (10 pipeline, 8 predictor/cache/bus) |
| Performance (tests/perf/loop_sum.S) | CPI 1.61 without the predictor, 1.21 with it (25 % fewer cycles); the caches add about 1 % |
| Formal: riscv-formal on the core (make formal) | 57 of 57 checks pass (results/formal_report.txt): all 37 instructions, PC continuity, uniqueness, causality, illegal instruction, liveness, hang, both bus checks and cover at depth 20, and the register check at depth 15 (5 hours; at depth 20 it has not finished in 7 hours) |
| Formal: memory system (make sva) | Proved for every reachable state: the AXI4-Lite master keeps the AXI rules and never reads while a store is in flight or buffered; the D-cache returns every load's program-order value; the I-cache keeps the FENCE.I contract (both caches at 4 lines and at 2 KB) |
| Planted bugs against the proofs | 16 of 18 caught (results/formal_mutants.txt); the 2 survivors are outside the proofs on purpose (divider arithmetic, CSR values) and simulation catches them |
| Generic synthesis (sv2v + Yosys, no cell library) | Core: 35,956 cells, about 6,900 flip-flops. With caches: 116,221 cells, about 46,000 flip-flops (cache arrays in flip-flops) |
| Place and route, timing, power | Waiting for OpenROAD-flow-scripts |

The three riscv-tests that do not pass test features this core leaves out on
purpose: misaligned access in hardware (ma_data), PMP (pmpaddr) and debug
triggers (breakpoint). They still run and are reported as SKIP with the reason.

On the riscv-tests and directed tests the predictor costs about 2 % instead
(CPI 1.327 against 1.302, both without caches): they are full of two-iteration
loops, which a bimodal predictor gets wrong on the way out. CoreMark will be
the real measurement.

## Running

From the repository root, in Linux or WSL:

    bash scripts/fetch_deps.sh     # riscv-tests at a pinned commit
    bash scripts/install_tools.sh  # Spike, RISCOF, riscv-arch-test into ~/riscv-tools
    make all                       # lint, unit, isa, directed, hw
    make negctl                    # inject 18 bugs, check that each is caught
    make lockstep                  # directed + riscv-tests compared with Spike
    make random SEEDS=1000         # random programs compared with Spike
    make compliance                # riscv-arch-test through RISCOF
    make perf                      # tests/perf in the four configurations
    make formal                    # riscv-formal on the core (57 checks, hours)
    make sva                       # memory-system proofs (minutes)
    python3 scripts/formal_mutants.py --work /tmp/fm --report results/formal_mutants.txt

The tools go to ~/riscv-tools (about 157 MB, plus the apt package
device-tree-compiler). bash ~/riscv-tools/uninstall.sh removes all of it.

make formal FORMAL_CHECKS="insn_add_ch0 reg_ch0" runs only the named checks.
The four divide checks take 30 to 60 minutes each, PC continuity and the
fetch-bus check 13 to 22 minutes, the rest about 2 minutes or less: about an
hour in all with FORMAL_JOBS=6, not counting the register and data-bus checks
(5 hours or more each).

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
multilib), Python 3, sv2v 0.0.13, Yosys 0.52 (with ABC), Icarus Verilog 12
(for gate-level simulation later), and in ~/riscv-tools: Spike (commit
7df94dc), RISCOF 1.25.3, riscv-arch-test 3.10.0, SymbiYosys 0.52, yices 2.8.0
and riscv-formal (commit c992aa6).

Still needed for the next steps:

| Tool | For |
| --- | --- |
| riscv-dv | constrained-random instruction streams |
| OpenROAD-flow-scripts | place and route, timing, power |
| A commercial simulator (lab license) | UVM and coverage |

## Layout

    rtl/core/        the core (one module per file; files.f lists all RTL in order)
    rtl/mem/         I-cache, D-cache with write buffer, AXI4-Lite master
    rtl/rv_top.sv    core + memory system
    tb/tb_top.sv     system testbench: AXI memory or TCMs, tohost, console, RVFI checks
    tb/unit/         block-level testbenches
    tests/directed/  directed tests (assembly), also run in lockstep with Spike
    tests/hw/        tests of core-specific features (not on Spike)
    tests/perf/      performance workloads
    scripts/         test runners, lockstep, negative controls, setup
    verif/riscof/    RISCOF plugins (this core and Spike)
    verif/formal/    riscv-formal wrapper and checks; sva/ memory-system proofs
    docs/            spec, verification plan, bug log, timing log
    results/         reports from the last run
