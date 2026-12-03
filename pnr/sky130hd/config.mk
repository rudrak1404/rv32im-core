# OpenROAD-flow-scripts design configuration: rv_chip on sky130hd.
#
# make pnr stages this file, constraint.sdc and the sv2v output of the RTL in
# $(BUILD)/pnr, which the ORFS container sees as /work.

export DESIGN_NAME     = rv_chip
export DESIGN_NICKNAME = rv32im
export PLATFORM        = sky130hd

export VERILOG_FILES = /work/src/rv_chip.v
export SDC_FILE      = /work/sky130hd/constraint.sdc

# floorplan from the cell area; placement density a little above the minimum
export CORE_UTILIZATION       = 40
export PLACE_DENSITY_LB_ADDON = 0.20

# repair timing on every violating endpoint, not only the worst ones
export TNS_END_PERCENT = 100

# Timing closure (docs/timing_log.md). Run 1 ended 0.05 ns short at 10 ns,
# with 9 pins over the max-slew limit and 1 over max cap: the repair steps
# aimed at exactly zero, and routing and extraction then took a little more.
# Repair with margin instead: setup slack +0.2 ns in the floorplan, CTS and
# global-route repairs, slew and capacitance 20 % under their limits.
export SETUP_SLACK_MARGIN = 0.2
export SLEW_MARGIN        = 20
export CAP_MARGIN         = 20
