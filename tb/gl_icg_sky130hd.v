// gl_icg_sky130.v - functional models of the sky130_fd_sc_hd clock-gating
// cells, for gate-level simulation (make gl, gl-coremark, gl-power).
//
// The cell models that Yosys writes from the Liberty file leave these cells
// out: the Liberty describes them with a clock-gating group, not a logic
// function. Each is a latch-based integrated clock gate: the enable is
// captured while the clock is low and the gated clock is CLK AND that value,
// so the enable may change at any time during the high phase without a
// glitch. sdlclkp adds a scan enable, ORed with GATE.
//
// Zero delay, like the other cell models: timing is the STA's job.

`timescale 1ns/1ps

module sky130_fd_sc_hd__dlclkp_1 (input CLK, input GATE, output GCLK);
  reg en;
  always @(CLK or GATE) if (!CLK) en = GATE;
  assign GCLK = CLK & en;
endmodule

module sky130_fd_sc_hd__dlclkp_2 (input CLK, input GATE, output GCLK);
  reg en;
  always @(CLK or GATE) if (!CLK) en = GATE;
  assign GCLK = CLK & en;
endmodule

module sky130_fd_sc_hd__dlclkp_4 (input CLK, input GATE, output GCLK);
  reg en;
  always @(CLK or GATE) if (!CLK) en = GATE;
  assign GCLK = CLK & en;
endmodule

module sky130_fd_sc_hd__sdlclkp_1 (input CLK, input GATE, input SCE, output GCLK);
  reg en;
  always @(CLK or GATE or SCE) if (!CLK) en = GATE | SCE;
  assign GCLK = CLK & en;
endmodule

module sky130_fd_sc_hd__sdlclkp_2 (input CLK, input GATE, input SCE, output GCLK);
  reg en;
  always @(CLK or GATE or SCE) if (!CLK) en = GATE | SCE;
  assign GCLK = CLK & en;
endmodule

module sky130_fd_sc_hd__sdlclkp_4 (input CLK, input GATE, input SCE, output GCLK);
  reg en;
  always @(CLK or GATE or SCE) if (!CLK) en = GATE | SCE;
  assign GCLK = CLK & en;
endmodule
