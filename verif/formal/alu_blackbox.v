// alu_blackbox.v - rv_alu for riscv-formal's "blackbox" option.
//
// riscv-formal defines RISCV_FORMAL_BLACKBOX_ALU in the consistency checks
// (reg, pc_fwd, pc_bwd, unique, causal, bus, hang, cover), never in the
// instruction checks or liveness. make formal wraps the real rv_alu in
// `ifndef RISCV_FORMAL_BLACKBOX_ALU and appends this file, so in those
// checks the ALU result is any value the solver likes, in every cycle.
//
// Why this is sound: the consistency checks are about where values go
// (an operand is the value last written to its register, the next PC
// follows, memory traffic matches the retired instructions), never about
// what the ALU computed; they must hold for any ALU result. The instruction
// checks, which use the real ALU, prove the computation.

`ifdef RISCV_FORMAL_BLACKBOX_ALU
module rv_alu (
  input  [3:0]  op,
  input  [31:0] a,
  input  [31:0] b,
  output [31:0] y
);
  (* anyseq *) wire [31:0] any_y;
  assign y = any_y;
endmodule
`endif
