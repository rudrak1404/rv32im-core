# rv_chip timing constraints (asap7, times in ps).
#
# One clock. The AXI port is timed against a virtual clock of the same period,
# with 20 % of the period on each side for the logic outside the chip.

current_design rv_chip

set clk_name      core_clock
set clk_port_name clk
set clk_period    1000
set clk_io_pct    0.2

set clk_port [get_ports $clk_port_name]
create_clock -name $clk_name -period $clk_period $clk_port
set clk_io_name vclk_$clk_name
create_clock -name $clk_io_name -period $clk_period

set non_clock_inputs [all_inputs -no_clocks]
set_input_delay  [expr $clk_period * $clk_io_pct] -clock $clk_io_name $non_clock_inputs
set_output_delay [expr $clk_period * $clk_io_pct] -clock $clk_io_name [all_outputs]
