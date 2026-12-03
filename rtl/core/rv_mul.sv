// rv_mul.sv - two-stage pipelined 33x33 signed multiplier.
//
// Stage 1 (EX): split operand B into a signed high half and an unsigned low
//               half and form two 33x17 partial products. These are
//               registered when the instruction moves from EX to MEM.
// Stage 2 (MEM): add the shifted partial products and select the low or high
//               word of the 64-bit result (the product modulo 2^64).
//
// Splitting the multiply across two stages keeps it off the EX critical path.
// The result is available at the end of MEM, so a dependent instruction that
// follows directly needs one stall cycle (handled like a load-use hazard).
//
// Low power: valid says a multiply is in EX. Without one, the operands are
// held at zero (operand isolation: the partial-product arrays do not toggle
// with every other instruction's operands) and the pipeline register keeps
// its value (its enable, en & valid, becomes a clock gate in synthesis). The
// register is read only for a multiply, so the result is unchanged.

module rv_mul
  import rv_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,
  input  logic        en,       // EX -> MEM transfer of the pipeline
  input  logic        valid,    // a multiply is in EX
  // stage 1 (EX)
  input  md_op_e      op,
  input  logic [31:0] a,
  input  logic [31:0] b,
  // stage 2 (MEM)
  output logic [31:0] result
);

  // Operand isolation
  logic [31:0] a_i, b_i;
  assign a_i = valid ? a : 32'd0;
  assign b_i = valid ? b : 32'd0;

  // Operand sign extension to 33 bits.
  logic a_signed, b_signed;
  assign a_signed = (op == MD_MULH) || (op == MD_MULHSU);
  assign b_signed = (op == MD_MULH);

  logic signed [32:0] a_s, b_s;
  assign a_s = {a_signed & a_i[31], a_i};
  assign b_s = {b_signed & b_i[31], b_i};

  // B = b_hi * 2^16 + b_lo, with b_hi signed (17 bits) and b_lo unsigned.
  logic signed [16:0] b_hi, b_lo;
  assign b_hi = b_s[32:16];
  assign b_lo = {1'b0, b_s[15:0]};

  // Only the low 64 bits of the 66-bit product are needed, so p_hi (which is
  // shifted left by 16) is kept to 48 bits; p_lo is the full 50-bit product.
  logic signed [47:0] p_hi;
  logic signed [49:0] p_lo;
  assign p_hi = a_s * b_hi;
  assign p_lo = a_s * b_lo;

  // Pipeline register.
  logic [47:0] p_hi_q;
  logic [49:0] p_lo_q;
  logic        hi_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_hi_q <= '0;
      p_lo_q <= '0;
      hi_q   <= 1'b0;
    end else if (en && valid) begin
      p_hi_q <= p_hi;
      p_lo_q <= p_lo;
      hi_q   <= (op != MD_MUL);
    end
  end

  // Stage 2: combine.
  logic [63:0] prod;
  assign prod = {p_hi_q, 16'b0} + {{14{p_lo_q[49]}}, p_lo_q};

`ifdef RISCV_FORMAL_ALTOPS
  // riscv-formal build only: a 32x32 multiply is out of reach for the
  // solvers, so the result is replaced by the stand-in formulas of
  // riscv-formal's ALTOPS models. The proof then covers everything around
  // the multiplier (operand forwarding, the two-stage timing, the late-result
  // stall, write-back); the arithmetic itself is checked by tb/unit/tb_muldiv.
  logic [31:0] alt_d, alt_q;
  always_comb begin
    unique case (op)
      MD_MULH:   alt_d = (a + b) ^ 32'hf658_3fb7;
      MD_MULHSU: alt_d = (a - b) ^ 32'hecfb_e137;
      MD_MULHU:  alt_d = (a + b) ^ 32'h949c_e5e8;
      default:   alt_d = (a + b) ^ 32'h5876_063e;   // MUL
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)           alt_q <= '0;
    else if (en && valid) alt_q <= alt_d;
  end
  assign result = alt_q;
`else
  assign result = hi_q ? prod[63:32] : prod[31:0];
`endif

endmodule
