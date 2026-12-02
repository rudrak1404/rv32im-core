// rv_div.sv - radix-2 restoring divider for DIV, DIVU, REM, REMU.
//
// Fixed latency: `start` loads the operands, then 32 iterations run, one bit
// per cycle, while `busy` is high. `done` stays high (with a valid `result`)
// until the pipeline accepts the result with `ack`. `kill` returns the unit
// to idle at once (pipeline flush).
//
// The signed forms divide the magnitudes and fix the signs afterwards. The
// RISC-V special cases fall out of this with one exception:
//   x / 0        -> quotient all ones (no sign fix), remainder x
//   -2^31 / -1   -> quotient -2^31, remainder 0 (the magnitude wraps)

module rv_div
  import rv_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,
  input  logic        start,
  input  logic        kill,
  input  logic        ack,
  input  md_op_e      op,
  input  logic [31:0] a,       // dividend
  input  logic [31:0] b,       // divisor
  output logic        busy,
  output logic        done,
  output logic [31:0] result
);

  typedef enum logic [1:0] { S_IDLE, S_BUSY, S_DONE } state_e;
  state_e state;

  logic [4:0]  count;
  logic [31:0] quo;        // dividend shifts out, quotient shifts in
  logic [31:0] rem;        // partial remainder (always < divisor)
  logic [31:0] divisor;
  logic        neg_q, neg_r, want_rem;

  // First value of the iteration counter: 32 iterations. The riscv-formal
  // build (ALTOPS, where the value does not come from the iterations) runs
  // only 4, so that a divide fits in a short proof; the state machine, the
  // stall, kill and ack paths are the same.
`ifdef RISCV_FORMAL_ALTOPS
  localparam logic [4:0] COUNT_START = 5'd28;
`else
  localparam logic [4:0] COUNT_START = 5'd0;
`endif

  logic is_signed;
  assign is_signed = (op == MD_DIV) || (op == MD_REM);

  logic [31:0] a_mag, b_mag;
  assign a_mag = (is_signed && a[31]) ? (~a + 32'd1) : a;
  assign b_mag = (is_signed && b[31]) ? (~b + 32'd1) : b;

  // One restoring step.
  logic [32:0] rem_shift, diff;
  assign rem_shift = {rem, quo[31]};
  assign diff      = rem_shift - {1'b0, divisor};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state    <= S_IDLE;
      count    <= '0;
      quo      <= '0;
      rem      <= '0;
      divisor  <= '0;
      neg_q    <= 1'b0;
      neg_r    <= 1'b0;
      want_rem <= 1'b0;
    end else if (kill) begin
      state <= S_IDLE;
    end else begin
      unique case (state)
        S_IDLE: if (start) begin
          state    <= S_BUSY;
          count    <= COUNT_START;
          quo      <= a_mag;
          rem      <= '0;
          divisor  <= b_mag;
          neg_q    <= is_signed && (a[31] ^ b[31]) && (b != 32'd0);
          neg_r    <= is_signed && a[31];
          want_rem <= (op == MD_REM) || (op == MD_REMU);
        end
        S_BUSY: begin
          if (!diff[32]) begin
            rem <= diff[31:0];
            quo <= {quo[30:0], 1'b1};
          end else begin
            rem <= rem_shift[31:0];
            quo <= {quo[30:0], 1'b0};
          end
          count <= count + 5'd1;
          if (count == 5'd31) state <= S_DONE;
        end
        S_DONE: if (ack) state <= S_IDLE;
        default: state <= S_IDLE;
      endcase
    end
  end

  assign busy = (state == S_BUSY);
  assign done = (state == S_DONE);

  logic [31:0] q_final, r_final;
  assign q_final = neg_q ? (~quo + 32'd1) : quo;
  assign r_final = neg_r ? (~rem + 32'd1) : rem;

`ifdef RISCV_FORMAL_ALTOPS
  // riscv-formal build only (see rv_mul.sv): the state machine and its
  // timing stay as they are, only the value is replaced by the ALTOPS
  // stand-in, computed from the operands captured at start.
  logic [31:0] alt_a, alt_b, alt_mask;
  md_op_e      alt_op;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      alt_a  <= '0;
      alt_b  <= '0;
      alt_op <= MD_DIV;
    end else if (!kill && state == S_IDLE && start) begin
      alt_a  <= a;
      alt_b  <= b;
      alt_op <= op;
    end
  end
  always_comb begin
    unique case (alt_op)
      MD_DIVU: alt_mask = 32'h10e8_fd70;
      MD_REM:  alt_mask = 32'h8da6_8fa5;
      MD_REMU: alt_mask = 32'h3138_d0e1;
      default: alt_mask = 32'h7f85_29ec;   // DIV
    endcase
  end
  assign result = (alt_a - alt_b) ^ alt_mask;
`else
  assign result  = want_rem ? r_final : q_final;
`endif

endmodule
