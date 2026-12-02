// rv_bpred.sv - branch predictor: direct-mapped BTB plus a 2-bit BHT.
//
// Lookup (IF, combinational on the fetch PC):
//   The BTB holds taken control-flow instructions: tag, target and whether
//   the entry is a conditional branch. A hit on a JAL/JALR entry predicts
//   taken; a hit on a branch entry predicts taken when its BHT counter is 2
//   or 3. Without a hit the prediction is PC + 4.
//
// Update (EX, once per instruction that leaves EX without an exception):
//   - conditional branch: the BHT counter moves toward the outcome;
//   - any taken branch or jump: the BTB entry is written with its target;
//   - an instruction that is not a branch or jump but was predicted taken
//     (stale entry, e.g. after FENCE.I rewrote the code): the entry is cleared.
//
// The prediction is only a guess: EX compares the real next PC with the
// predicted one and redirects on any difference, so a wrong or stale entry
// costs cycles, never correctness.

module rv_bpred #(
  parameter int BTB_ENTRIES = 64,
  parameter int BHT_ENTRIES = 256
) (
  input  logic        clk,
  input  logic        rst_n,

  // Lookup
  input  logic [31:2] pc,
  output logic        pred_taken,
  output logic [31:0] pred_target,

  // Update
  input  logic        upd_valid,
  input  logic [31:2] upd_pc,
  input  logic        upd_is_br,       // conditional branch
  input  logic        upd_taken,       // branch taken, or a jump
  input  logic [31:2] upd_target,      // the target when upd_taken
  input  logic        upd_pred_taken   // this instruction was predicted taken
);

  localparam int BI = $clog2(BTB_ENTRIES);
  localparam int HI = $clog2(BHT_ENTRIES);
  localparam int TW = 30 - BI;          // tag: pc[31:2+BI]

  logic [BTB_ENTRIES-1:0] btb_valid;
  logic                   btb_is_br [BTB_ENTRIES];
  logic [TW-1:0]          btb_tag   [BTB_ENTRIES];
  logic [29:0]            btb_tgt   [BTB_ENTRIES];
  logic [1:0]             bht       [BHT_ENTRIES];

  // ---------------------------------------------------------------- lookup
  logic [BI-1:0] l_bi;
  logic [HI-1:0] l_hi;
  logic          l_hit;

  assign l_bi        = pc[2 +: BI];
  assign l_hi        = pc[2 +: HI];
  assign l_hit       = btb_valid[l_bi] && (btb_tag[l_bi] == pc[31 -: TW]);

`ifdef RV_FORMAL_FREE_PRED
  // riscv-formal build: the solver picks any prediction in every cycle, so
  // the proofs show the pipeline is correct whatever the predictor says (a
  // superset of what the BTB and BHT can produce), and the 4,000 bits of
  // predictor state drop out of the model.
  (* anyseq *) logic        free_taken;
  (* anyseq *) logic [29:0] free_target;
  assign pred_taken  = free_taken;
  assign pred_target = {free_target, 2'b00};
`else
  assign pred_taken  = l_hit && (!btb_is_br[l_bi] || bht[l_hi][1]);
  assign pred_target = {btb_tgt[l_bi], 2'b00};
`endif

  // ---------------------------------------------------------------- update
  logic [BI-1:0] u_bi;
  logic [HI-1:0] u_hi;
  logic          btb_write, btb_clear;

  assign u_bi      = upd_pc[2 +: BI];
  assign u_hi      = upd_pc[2 +: HI];
  assign btb_write = upd_valid && upd_taken;
  assign btb_clear = upd_valid && !upd_taken && !upd_is_br && upd_pred_taken;

  function automatic logic [1:0] count(input logic [1:0] c, input logic taken);
    if (taken) return (c == 2'b11) ? c : c + 2'b01;
    return (c == 2'b00) ? c : c - 2'b01;
  endfunction

  // Valid bits and counters are reset; the rest only matters behind a valid bit.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      btb_valid <= '0;
      for (int i = 0; i < BHT_ENTRIES; i++) bht[i] <= 2'b01;   // weakly not taken
    end else begin
      if (btb_write)      btb_valid[u_bi] <= 1'b1;
      else if (btb_clear) btb_valid[u_bi] <= 1'b0;
      if (upd_valid && upd_is_br) bht[u_hi] <= count(bht[u_hi], upd_taken);
    end
  end

  always_ff @(posedge clk) begin
    if (btb_write) begin
      btb_is_br[u_bi] <= upd_is_br;
      btb_tag[u_bi]   <= upd_pc[31 -: TW];
      btb_tgt[u_bi]   <= upd_target[31:2];
    end
  end

endmodule
