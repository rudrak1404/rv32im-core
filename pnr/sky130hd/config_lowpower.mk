# OpenROAD-flow-scripts configuration for the low-power layout (week 7,
# docs/low_power.md): the base configuration plus clock gating inferred in
# synthesis.
#
#   make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp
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
