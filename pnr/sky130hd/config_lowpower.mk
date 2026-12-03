# OpenROAD-flow-scripts configuration for the low-power layout (week 7,
# docs/low_power.md): the base configuration plus clock gating inferred in
# synthesis.
#
#   make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp3
#
# (lp, lp2 and lp3 were the steps toward this file; docs/timing_log.md runs
# 8 to 10.)
#
# Every group of at least 4 flip-flops sharing a clock and an enable gets a
# latch-based clock gate (sky130_fd_sc_hd__dlclkp) in place of its enable,
# except the core's own flip-flops (rv_core: pipeline registers, register
# file, branch predictor, CSRs, multiplier, divider). Gating everything was
# tried first (variant cg): 30 % less power at default activity, but the
# gate enables of the pipeline registers come from the stall logic, which is
# deep, and the layout missed 10 ns by 0.25 ns. The cache arrays, written a
# line at a time but clocked every cycle, are most of the flip-flops and
# have simple enables.

include /work/sky130hd/config.mk

export INFER_CLKGATES              = 1
export INFER_CLKGATES_MIN_NET_SIZE = 4
# keep rv_core a module until clock gating, so it can be left out; the
# pattern has a * at both ends because Yosys names the parameterized module
# with a $paramod prefix and its parameter values after the name
export SYNTH_KEEP_MODULES          = *rv_core*
export INFER_CLKGATES_EXCLUDE      = *rv_core*

# Timing closure (docs/timing_log.md). Run lp, with the base margins, ended
# 0.037 ns short on one path into the multiplier's product register (the
# operand isolation adds a gate on what was already the slowest path) with
# one slew and one capacitance violation. Repair with more margin.
export SETUP_SLACK_MARGIN = 0.3
export SLEW_MARGIN        = 30
export CAP_MARGIN         = 30

# Clock tree without sink clustering (ORFS passes -sink_clustering_enable
# by default). With clustering, CTS split the 113 inferred clock gates into
# 7,415 copies, one per sink cluster (CTS-0233), and each copy is clocked
# every cycle: the clock network grew from 66 to 95 mW and ate most of the
# saving (variant lp2). Without it each gate stays one cell (variant lp3).
export CTS_ARGS = -repair_clock_nets

