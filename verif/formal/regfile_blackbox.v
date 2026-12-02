// regfile_blackbox.v - rv_regfile for riscv-formal's "blackbox" option.
//
// riscv-formal defines RISCV_FORMAL_BLACKBOX_REGS in every check except the
// register check. make formal wraps the real rv_regfile in
// `ifndef RISCV_FORMAL_BLACKBOX_REGS and appends this file, so those checks
// see a register file whose reads return any value the solver likes (x0
// still reads 0).
//
// Why this is sound: an instruction check compares the instruction's result
// with the operand values reported on RVFI, so it holds for any operand
// values; the register check (real register file) proves separately that
// the operands reported on RVFI are the values last written to those
// registers. Together they cover what one check on the real register file
// would, and each is far smaller for the solver.

`ifdef RISCV_FORMAL_BLACKBOX_REGS
module rv_regfile (
  input         clk,
  input         rst_n,
  input  [4:0]  raddr1,
  output [31:0] rdata1,
  input  [4:0]  raddr2,
  output [31:0] rdata2,
  input         we,
  input  [4:0]  waddr,
  input  [31:0] wdata
);
  (* anyseq *) wire [31:0] any1;
  (* anyseq *) wire [31:0] any2;
  assign rdata1 = (raddr1 == 5'd0) ? 32'd0 : any1;
  assign rdata2 = (raddr2 == 5'd0) ? 32'd0 : any2;
endmodule
`endif
