# Low power (week 7)

The baseline layout (sky130hd, 512-byte caches, 10 ns) uses 151.8 mW
running CoreMark, and about 94 % of that is the clock: the flip-flops'
clock pins (75.9 mW) and the clock tree (66.2 mW), against 9.7 mW of logic
(docs/physical_design.md, results/power_baseline.txt). Most of the 16,877
flip-flops sit in the cache arrays and the branch predictor, which are
written rarely but clocked every cycle. So the changes go after the clock
first.

## Changes

1. Clock gating, inferred in synthesis (ORFS INFER_CLKGATES=1,
   pnr/sky130hd/config_lowpower.mk): Yosys's clockgate pass replaces the
   enable of every group of flip-flops that share a clock and an enable (at
   least 4 of them) with a latch-based clock-gating cell
   (sky130_fd_sc_hd__dlclkp) and plain flip-flops. The RTL keeps describing
   enable flip-flops, so simulation, the formal proofs, the UVM testbench and
   the equivalence miters see the same design; the gating exists only in the
   netlist, and gate-level simulation (tb/gl_icg_sky130hd.v models the cell)
   checks it.
   Gating every group (layout variant cg) missed 10 ns by 0.25 ns: the
   enables of the pipeline registers come from the stall logic, which is
   deep, and a gate's enable must settle before the clock rises. The
   low-power layout (variant lp) therefore gates everything outside the core
   (the caches, their write buffer and fill logic, the bus interface: most of
   the flip-flops, with simple enables) and leaves the core's own flip-flops
   as they were (SYNTH_KEEP_MODULES / INFER_CLKGATES_EXCLUDE on rv_core).
2. Multiplier operand isolation (rtl/core/rv_mul.sv): the multiplier's
   inputs are held at zero unless a multiply is in EX, so its two
   partial-product arrays no longer switch with every other instruction's
   operands, and its 99-bit pipeline register loads only for a multiply.
   (The core is not clock gated, so that register keeps its clock; the
   saving is the switching of the arrays and of the register's data.)
3. Fetch: checked, nothing to change. The instruction cache registers the
   fetch address, and the core holds the address while it stalls, so the
   arrays and the tag compare see no new address during a stall.

## Results

(filled in from the runs: results/power_*.txt, the ORFS reports)

| Design | CoreMark power (mW) | Energy per iteration (uJ) | Clock tree (mW) | Cell area (um^2) | Setup slack at 10 ns | Clock-gating cells |
| --- | --- | --- | --- | --- | --- | --- |
| Baseline (week 6) | 151.84 | 828.4 | 66.18 | 852,922 | +0.258 ns | 0 |
| Clock gating only | | | | | | |
| Clock gating + operand isolation | | | | | | |

## Verification of the changed design

Everything the baseline was checked with, rerun on the changed RTL (branch
lowpower), with the same results:

| Check | Result |
| --- | --- |
| Lint (-Wall), unit testbenches | clean; 4 of 4 pass (104,802 multiply/divide checks) |
| riscv-tests, directed, hw | 63 of 66 (3 skipped by design), 9 of 9, 3 of 3 |
| Negative controls | 18 of 18 caught |
| Lockstep with Spike | 74 of 75 match (the known tselect difference), 22,104 instructions including the new memsys case |
| Random programs vs Spike | 1,000 of 1,000, 409,709 instructions, 0 mismatches |
| riscv-arch-test (RISCOF) | 63 of 63 |
| UVM testbench, functional coverage | 419 of 422 (the 3 known), 182,442 instructions vs Spike (with the new memsys case), 0 failures; coverage 100 % of 756 bins |
| Equivalence with ultraembedded's riscv_core | 10 of 10 miters pass (multiply/divide included), 10 of 10 negative controls fail |
| riscv-formal, the four multiply checks | pass at depth 20 |
| Mutation campaign (100 mutants, seed 2026) | 93 of 100 killed; the 7 survivors are 3 equivalent and 4 performance only, each with its reason in the report |

The mutation campaign samples sites from the RTL, so the changed files gave
it a different set of 100 mutants. Its first run left 8 survivors without a
note. Looking at them found one real gap in the tests: a store that hits a
cached line while the write buffer is full could be dropped and nothing
noticed (two mutants of the D-cache's ld_hit did exactly that). The new
case 10 of tests/directed/memsys.S (16 back-to-back stores to cached lines,
so they hit with the buffer full) kills both. A third survivor, rvfi_halt
tied to 1, is killed by a new testbench check (the core never halts). The
others are equivalent or cost only performance, and say so in the report.
