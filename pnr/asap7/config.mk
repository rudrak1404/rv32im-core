# OpenROAD-flow-scripts design configuration: rv_chip on asap7.
#
# asap7 is a predictive 7 nm FinFET PDK for research and teaching: not a
# manufacturable process, so its runs are a comparison with sky130hd (the
# real, signed-off target), not a second tapeout candidate. Time is in ps.

export DESIGN_NAME     = rv_chip
export DESIGN_NICKNAME = rv32im
export PLATFORM        = asap7

export VERILOG_FILES = /work/src/rv_chip.v
export SDC_FILE      = /work/asap7/constraint.sdc

# Detailed routing with 16 threads ran out of the laptop's 11 GB (peak
# 11.2 GB, killed by the kernel); the router's memory grows with threads.
export NUM_CORES = 4

# as ORFS's asap7 ibex example
export CORE_UTILIZATION       = 40
export CORE_ASPECT_RATIO      = 1
export CORE_MARGIN            = 2
export PLACE_DENSITY_LB_ADDON = 0.20
export TNS_END_PERCENT        = 100

# Timing closure (docs/timing_log.md). Run 3 ended 2.8 ps short at 1000 ps on
# 3 endpoints, with 302 pins over the 320 ps max-slew limit after routing:
# the same picture as sky130hd run 1. Same fix, with the setup margin at the
# same 2 % of the period (20 ps). Run 4 closed setup but left 34 pins on 3
# buffered nets up to 26 ps over the slew limit: after global routing every
# net had 65 ps of slew slack, and detailed-route extraction then came out up
# to about 35 % slower on those nets. Slew margin 40 % on asap7.
# Run 5 then met every slew limit but missed setup by 10.7 ps: global routing
# ended at +20 ps (the margin) and detailed routing and extraction took 31 ps
# (9 ps in run 4). Setup margin 50 ps, 5 % of the period.
export SETUP_SLACK_MARGIN = 50
export SLEW_MARGIN        = 40
export CAP_MARGIN         = 20
