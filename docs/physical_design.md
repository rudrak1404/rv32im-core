# Physical design (week 6)

From RTL to a routed layout with OpenROAD-flow-scripts (ORFS) on sky130hd, the
SkyWater 130 nm open PDK, plus a comparison run on asap7. Every number here
comes from an ORFS report or a logged run; docs/timing_log.md has one row per
place-and-route run.

## What goes through the flow

pnr/rv_chip.sv: rv_top (the core, I-cache, D-cache with write buffer, AXI4-Lite
master) with 512-byte caches and the branch predictor on, and only the pins a
chip needs: clock, reset and the AXI port. The RVFI retire port is left
unconnected, so synthesis removes its logic. 512 bytes per cache keeps the
flip-flop cache arrays within what this laptop (11 GB) can place and route;
2 KB stays the simulation default. Before the layout, the 512-byte
configuration passed riscv-tests (63 of 63), the directed and hw tests
(9 and 3), and 200 random programs against Spike with 40 % AXI stalls (85,574
instructions, 0 mismatches).

## Flow

    make pnr [PLATFORM=sky130hd|asap7] [PNR_TARGET=synth|floorplan|place|cts|route|finish|drc|lvs]
    make gl               gate-level simulation of the routed netlist
    make gl-compliance    riscv-arch-test on the routed netlist

ORFS runs from its official Docker image (openroad/orfs, pinned tag in
scripts/install_tools.sh), with KLayout added for the GDS, DRC and LVS steps.
make pnr converts the RTL with sv2v and runs ORFS with pnr/<platform>/config.mk
and constraint.sdc. Synthesis is Yosys inside ORFS.

Constraints: one clock, core_clock on clk; the AXI port against a virtual
clock of the same period with 20 % of the period on each side.

## sky130hd result (results/pnr_sky130hd.txt)

| | |
| --- | --- |
| Clock | 10 ns (100 MHz), typical corner (tt, 25 C, 1.8 V) |
| Setup | worst slack +0.258 ns, total negative slack 0, fmax 102.6 MHz |
| Hold | worst slack +0.453 ns, 0 violations |
| Max slew, max capacitance, max fanout | 0 violations |
| Clock skew | 0.212 ns |
| Cells | 45,675 after synthesis; 16,877 flip-flops (13,640 in the cache, predictor and register-file arrays); no latches |
| Area | 852,922 um^2 of cells in a 1.84 mm^2 core (die 1.86 mm^2, about 1.36 mm square), 46 % utilization |
| Detailed routing | 0 DRC violations |
| DRC (KLayout, the platform's sky130hd deck, on the final GDS) | 0 violations (19 minutes, peak 9.6 GB) |
| LVS (KLayout, final GDS against the routed netlist) | netlists match (3 h 44 min, peak 1.5 GB) |
| Power | 151.8 mW running CoreMark (switching activity from gate-level simulation, see below); 142.7 mW at ORFS's default activity |
| Runtime | about 51 minutes for the whole flow, 23 of them in detailed routing |

Worst setup path: from the destination-register field of WB (w_rd) through
the forwarding compare and operand mux into the first stage of the multiplier
(the 33x17 partial products), all in EX.

![sky130hd layout](images/layout_sky130hd.webp)

Routing congestion after global routing (red: demand close to the routing
capacity); detailed routing finishes with 0 violations:

![sky130hd routing congestion](images/congestion_sky130hd.webp)

The clock tree, by insertion delay (one balanced tree for all 16,877
flip-flops, 0.21 ns of skew); docs/low_power.md shows the gated one:

![sky130hd clock tree](images/clock_tree_sky130hd.webp)

### Timing closure

| Run | Change | Setup WNS | Hold WNS | Slew / cap violations |
| --- | --- | --- | --- | --- |
| 1 | first run at 10 ns: utilization 40 %, default repair | -0.051 ns | +0.361 ns | 9 / 1 |
| 2 | repair with margin: setup +0.2 ns in the floorplan, CTS and global-route repairs; slew and capacitance 20 % under their limits | +0.258 ns | +0.453 ns | 0 / 0 |

After placement, CTS and global routing, run 1 had small positive slack (0.13
and 0.05 ns); detailed routing and extraction then took a little more, and
the repair steps had aimed at exactly zero. Repairing with margin closes it
for 0.8 % more cell area. The clock target came from the data: the first
synthesis and placement estimated fmax at about 100 MHz.

## asap7 comparison (results/pnr_asap7.txt)

asap7 is a predictive 7 nm FinFET PDK for research and teaching, not a
manufacturable process: this is a comparison, not a second tapeout target.
Same RTL and flow; the clock and I/O constraints are scaled by ten (1 GHz,
20 % of the period on each side of the AXI port). Typical corner on both.

| | sky130hd | asap7 | asap7 against sky130hd |
| --- | --- | --- | --- |
| Clock target | 10 ns (100 MHz) | 1000 ps (1 GHz) | 10 times the frequency |
| Setup | worst slack +0.258 ns, fmax 102.6 MHz | worst slack +36.7 ps, fmax 1038 MHz | |
| Hold | worst slack +0.453 ns | worst slack +28.3 ps | |
| Max slew, max capacitance, max fanout | 0 violations | 0 violations | |
| Clock skew | 0.212 ns (2.1 % of the period) | 28.3 ps (2.8 %) | |
| Cells after synthesis | 45,675 | 102,952 | asap7 has no flip-flop with an enable, so each of the 13,640 enable flip-flops becomes a flip-flop plus enable logic |
| Cell area | 852,922 um^2 | 13,530 um^2 | 1/63 |
| Die | 1.86 mm^2 | 0.034 mm^2 (about 185 um square) | 1/54 |
| Power at ORFS's default activity | 142.7 mW, 1.43 nJ per cycle | 50.5 mW, 51 pJ per cycle | 1/28 of the energy per cycle |
| Worst setup path | WB destination register, forwarding compare, multiplier stage 1 | instruction in EX, branch resolution, BTB tag write (predictor update) | |
| Detailed-route DRC | 0 violations | 0 violations | |
| KLayout DRC | 0 violations | not finished: the asap7 deck ran out of the laptop's memory after 47 minutes (11 GB) | |
| LVS | netlists match | not run: ORFS has no LVS deck for asap7 | |
| Runtime | about 51 minutes | about 84 minutes, 53 of them in detailed routing | |

Detailed routing on asap7 needs about 10.9 GB with 4 threads (NUM_CORES in
pnr/asap7/config.mk); with 16 it ran out of the laptop's memory.

![asap7 layout](images/layout_asap7.webp)

### Timing closure on asap7

| Run | Change | Setup WNS | Hold WNS | Slew / cap violations |
| --- | --- | --- | --- | --- |
| 3 | first run at 1000 ps: utilization 40 %, default repair | -2.8 ps | +24.0 ps | 302 / 0 |
| 4 | the sky130hd fix: setup margin 20 ps (2 % of the period, as on sky130hd), slew and capacitance 20 % | +11.0 ps | +23.4 ps | 34 / 0 |
| 5 | slew margin 40 % | -10.7 ps | +22.9 ps | 0 / 0 |
| 6 | setup margin 50 ps | +36.7 ps | +28.3 ps | 0 / 0 |

The repair steps run on estimated wires after global routing. On asap7,
detailed routing and extraction move the numbers more than on sky130hd: in
run 4 the three nets still over the slew limit came out about 35 % slower
than their estimate, and setup lost 9 ps (run 4) and 31 ps (run 5) between
global routing and the end of the flow. The margins cover that for under 1 %
more cell area (13,453 to 13,530 um^2).

## Gate-level simulation

tb/tb_top.sv with -DGATE_LEVEL runs the routed netlist (6_final.v) in
Verilator, with every standard cell as a functional model that Yosys writes
from the sky130hd Liberty file (zero delay: timing is the STA's job). The
only cells without a model are the clock-gating cells, which this netlist
does not use; the low-power netlists do, and tb/gl_icg_sky130hd.v models them
(docs/low_power.md). Without RVFI, the testbench ends a test on its
tohost write over AXI and takes console output from the bus.

| Suite | Result |
| --- | --- |
| riscv-tests, directed and hw tests (make gl) | 75 of 75 pass, 3 skipped by design (results/gl_report.txt) |
| riscv-arch-test through RISCOF (make gl-compliance) | 63 of 63, signatures match Spike (results/gl_compliance_report.txt) |
| CoreMark, 10 iterations (make gl-coremark) | Passes CoreMark's CRC checks; 5,458,226 timed cycles, the same as the RTL with 512-byte caches: 1.83 CoreMark/MHz, 183 iterations/s at 100 MHz (not a certified score; results/gl_coremark_report.txt) |

The synthesis netlist passed the same 75 before place and route.

## Power from CoreMark's switching activity (make gl-power)

The routed sky130hd netlist runs one CoreMark iteration in gate-level
simulation (Verilator 5.046 with --trace-saif). CoreMark built with
-DPOWER_WINDOW writes markers at the start and end of its timed part, and
the testbench (+dump_window) records the switching activity of every net
between them: 545,590 cycles. OpenROAD's report_power reads that SAIF file
with the routed design and its parasitics (scripts/power_run.py,
scripts/power.tcl). 194,137 pins get their activity from the simulation, 2
do not.

| Group | Default activity (mW) | CoreMark activity (mW) |
| --- | --- | --- |
| Sequential (flip-flops) | 75.36 | 75.94 |
| Combinational | 1.16 | 9.72 |
| Clock tree | 66.18 | 66.18 |
| Total | 142.70 | 151.84 |

At 100 MHz that is 1.52 nJ per cycle and 828 uJ per CoreMark iteration
(results/power_baseline.txt). About 94 % of the power is the clock: the
flip-flops' internal power is almost all from their clock pins (16,877
flip-flops, most of them in the cache arrays and the branch predictor, which
are written rarely but clocked every cycle), plus the clock tree. That is
what week 7's clock gating goes after: the low-power layout runs CoreMark
at 64.65 mW (docs/low_power.md).

Notes:
- Verilator leaves signals whose names start with an underscore out of its
  traces unless --trace-underscore is given; without it, 30 % of the
  netlist's pins (Yosys names nets _123_) had no activity, and the total
  came out 1.5 mW higher.
- Typical corner, 25 C, 1.8 V; the clock at 10 ns as in the SDC.

## Not done yet

- Signoff at the slow and fast corners: the ORFS sky130hd platform ships only
  the typical library, so setup and hold are signed off at tt only.
