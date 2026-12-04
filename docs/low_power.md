# Low power (week 7)

Result: the low-power layout (lp3) runs CoreMark at 64.65 mW against the
baseline's 151.84 mW, 57 % less power and energy, at the same 10 ns and
the same cycle count. It meets setup and hold with 0 slew, capacitance and
fanout violations, 0 routing DRC errors, 0 violations in KLayout's DRC on
its GDS (16 minutes), and KLayout's LVS finds its layout and netlist the
same circuit (4 hours 16 minutes): the same signoff as the baseline.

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

Power running CoreMark (switching activity of one iteration's timed part
from gate-level simulation of the routed netlist, report_power at the
typical corner with parasitics; make gl-power), at 10 ns:

| Layout | CoreMark power (mW) | Energy per iteration (uJ) | Flip-flops (mW) | Clock network incl. gates (mW) | Logic (mW) | Cell area (um^2) | Setup slack at 10 ns | Clock-gating cells |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Baseline (week 6) | 151.84 | 828.4 | 75.94 | 66.18 | 9.72 | 852,922 | +0.258 ns | 0 |
| Everything gated (cg) | 111.00 | 605.6 | 6.57 | 95.30 | 9.13 | 880,660 | -0.247 ns (95 endpoints) | 11,475 |
| Gating outside the core + operand isolation (lp) | 132.79 | 724.5 | 28.83 | 94.66 | 9.30 | 891,056 | -0.037 ns (1 endpoint) | 7,415 |
| As lp, clock tree without sink clustering (lp3) | 64.65 | 352.7 | 28.78 | 26.64 | 9.22 | 759,293 | +0.154 ns (all checks met) | 113 |
| Control: baseline, clock tree without sink clustering, no gating (base_nc) | 176.11 | 960.8 | 76.03 | 90.33 | 9.75 | 881,251 | +0.290 ns (all checks met) | 0 |

Reading the cg row: gating removes nearly all of the flip-flops' clock-pin
power (75.9 to 6.6 mW), but the clock network grows from 66.2 to 95.3 mW:
it now includes the gates themselves. Synthesis inferred 233 of them;
OpenROAD's clock-tree synthesis split them into 11,475 (cells named
splitgate_*), each with its own internal power. The net saving is 27 %.
It does not meet 10 ns, so it is a reference point, not the result.

The lp row: leaving the core's own flip-flops ungated keeps 28.8 mW in the
flip-flops, and the clock network is again about 95 mW. Where that comes
from: OpenROAD's clock-tree synthesis "split 113 clock gates into 7,415
copies, one per sink cluster" (CTS-0233 in the log): with sink clustering
on, as ORFS sets it, every cluster of a few flip-flops gets its own copy of
its gate, and every copy is clocked every cycle. So most of what gating
saves at the flip-flops reappears in the gates. The next run (lp3) builds
the clock tree without sink clustering, to keep one gate per group.

The lp3 row is the result. Without sink clustering (CTS_ARGS =
-repair_clock_nets in pnr/sky130hd/config_lowpower.mk) each of the 113
clock gates stays one cell, with a buffer tree behind it that toggles only
while the gate is open. The clock network falls from 66.2 mW (baseline) to
26.6 mW and the flip-flops from 75.9 to 28.8 mW (what is left there is
mostly the core's own flip-flops, which are not gated); logic stays at
about 9.2 mW. CoreMark runs at 64.65 mW, 352.7 uJ per iteration: 57 % less
than the baseline, with the same 5,458,226 timed cycles at 10 ns.

The layout is also smaller. Synthesis turned 10,120 of the 13,640 enable
flip-flops (sky130_fd_sc_hd__edfxtp, 30 um^2 each) into plain ones (dfxtp,
20 um^2) behind the gates: cell area 852,922 to 759,293 um^2 after place
and route, and the die 1.86 to 1.61 mm^2 at the same utilization. The cost
is clock skew, 0.99 ns instead of 0.21 ns, because the tree is no longer
built around balanced clusters; hold is still met by 0.451 ns and setup by
0.154 ns, with 0 slew, capacitance and fanout violations and 0 routing DRC
errors (results/pnr_sky130hd_lp3.txt, docs/timing_log.md run 10).

Is the saving the gating's, or the clock tree's? The control layout
(base_nc) answers it: the week-6 RTL and configuration, with the clock tree
built without sink clustering and nothing gated (CTS_ARGS = -repair_clock_nets
only; the same 45,675 cells after synthesis). It uses 176.11 mW running
CoreMark, 16 % more than the baseline: without clustering, a tree that
reaches every flip-flop needs more buffering (cell area 852,922 to 881,251
um^2) and its clock network costs 90.3 mW instead of 66.2 mW. So building
the tree without clustering does not save power by itself; it pays off only
with the gates, which then stop whole subtrees while their flip-flops hold.
lp3's saving is the gating's (results/power_base_nc.txt,
results/pnr_sky130hd_base_nc.txt).

Operand isolation's share is small and cannot be separated in these
numbers: logic power moves between 9.1 and 9.8 mW across the layouts, and cg
(without isolation) has the lowest.

The two clock trees by insertion delay: the baseline's, one balanced tree
to every flip-flop, and lp3's, where each clock gate drives its own subtree
and the subtrees end at different delays (the 0.99 ns skew):

![baseline clock tree](images/clock_tree_sky130hd.webp)
![lp3 clock tree](images/clock_tree_lp3.webp)

Measuring the lp layout also needed a fix to the power flow: with rv_core
kept as a module, the netlist has a level of hierarchy, and the gate-level
simulation writes its nets as u_top.u_core/net6244. OpenSTA rejects a '/'
in a SAIF name, and an escaped one does not match the net inside the
instance u_top.u_core. scripts/power_run.py now rebuilds the hierarchy in
the SAIF (nested INSTANCE blocks); on the baseline, which has none, the
result is unchanged (151.842 mW, 2 pins unannotated), and on lp every pin
but 2 is annotated.

The gated netlists compute the same as the baseline: make gl (75 of 75,
3 skipped by design) and make gl-coremark (the same 5,458,226 timed
cycles) pass on cg and on lp3, with tb/gl_icg_sky130hd.v modelling the
gates.

To rebuild and measure the low-power layout:

    make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp3
    make gl gl-coremark PNR_VARIANT=lp3
    make gl-power PNR_VARIANT=lp3 POWER_TAG=lp3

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
