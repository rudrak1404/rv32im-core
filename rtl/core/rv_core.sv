// rv_core.sv - 5-stage in-order RV32IM + Zicsr core (machine mode only).
//
//   IF  : PC register and branch prediction (BTB + BHT); the instruction
//         memory returns the word for pc_f one cycle after its address was
//         presented.
//   ID  : decode, register file read, load-use / late-result hazard check.
//   EX  : forwarding, ALU, branch resolution, multiplier stage 1, divider,
//         data memory request (address, byte enables, store data).
//   MEM : commit point. Load data, multiplier stage 2, CSR access, trap
//         entry and MRET. Exceptions are taken here, so they are precise.
//   WB  : register write and the RVFI retire trace.
//
// Hazards
//   - Full forwarding from EX/MEM and MEM/WB into EX.
//   - Loads, multiplies and CSR reads produce their value in MEM ("late"
//     results); a dependent instruction directly behind one stalls 1 cycle.
//   - Divides stall EX for the divider latency.
//   - Branches and jumps resolve in EX against the next PC predicted in IF;
//     a misprediction costs 2 cycles. With BPRED = 0 the prediction is always
//     PC + 4, so every taken branch or jump costs 2 cycles.
//   - imem_wait / dmem_wait freeze IF..MEM; WB always drains.
//
// Performance counters (mhpmcounter3-6): branch/jump mispredictions,
// branches and jumps, I-cache misses and D-cache misses (the last two come
// from the memory system through ev_icache_miss / ev_dcache_miss).

module rv_core
  import rv_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h8000_0000,
  parameter bit          BPRED    = 1'b1          // branch predictor on
) (
  input  logic        clk,
  input  logic        rst_n,

  // Instruction memory: synchronous read, data valid the cycle after imem_addr.
  output logic [31:0] imem_addr,
  input  logic [31:0] imem_rdata,
  input  logic        imem_wait,

  // Data memory: request at the end of EX, read data during MEM.
  output logic        dmem_req,
  output logic        dmem_we,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_addr,
  output logic [31:0] dmem_wdata,
  input  logic [31:0] dmem_rdata,
  input  logic        dmem_wait,

  // FENCE.I leaves EX this cycle: the instruction cache must drop every line
  output logic        fence_i,

  // Memory-system events for the performance counters (one pulse per miss)
  input  logic        ev_icache_miss,
  input  logic        ev_dcache_miss,

  // RVFI retire trace (aligned-memory convention: word address + lane masks)
  output logic        rvfi_valid,
  output logic [63:0] rvfi_order,
  output logic [31:0] rvfi_insn,
  output logic        rvfi_trap,
  output logic        rvfi_halt,
  output logic        rvfi_intr,
  output logic [1:0]  rvfi_mode,
  output logic [1:0]  rvfi_ixl,
  output logic [4:0]  rvfi_rs1_addr,
  output logic [4:0]  rvfi_rs2_addr,
  output logic [31:0] rvfi_rs1_rdata,
  output logic [31:0] rvfi_rs2_rdata,
  output logic [4:0]  rvfi_rd_addr,
  output logic [31:0] rvfi_rd_wdata,
  output logic [31:0] rvfi_pc_rdata,
  output logic [31:0] rvfi_pc_wdata,
  output logic [31:0] rvfi_mem_addr,
  output logic [3:0]  rvfi_mem_rmask,
  output logic [3:0]  rvfi_mem_wmask,
  output logic [31:0] rvfi_mem_rdata,
  output logic [31:0] rvfi_mem_wdata
);

  // ==========================================================================
  // Pipeline control (driven further down)
  // ==========================================================================
  logic        freeze;          // a memory is not ready: IF..MEM hold
  logic        load_use;        // ID depends on a late result in EX
  logic        div_stall;       // EX holds a divide that is not finished
  logic        hold_m, hold_e, hold_d, hold_f;
  logic        redirect_m;      // trap or MRET at the commit point
  logic        redirect_e;      // taken branch / jump / FENCE.I in EX
  logic [31:0] target_m, target_e;

  assign freeze = imem_wait || dmem_wait;
  assign hold_m = freeze;
  assign hold_e = freeze || div_stall;
  assign hold_d = hold_e || load_use;
  assign hold_f = hold_d;

  // ==========================================================================
  // IF
  // ==========================================================================
  logic [31:0] pc_f, pc_next;
  logic        f_valid;         // imem_rdata holds the word at pc_f
  logic        f_pred_taken;
  logic [31:0] f_pred_target, f_pred_npc;

  // Branch predictor update (driven in EX)
  logic        bp_upd_valid, bp_upd_is_br, bp_upd_taken, bp_upd_pred_taken;
  logic [31:2] bp_upd_pc, bp_upd_target;

  if (BPRED) begin : g_bpred
    rv_bpred u_bpred (
      .clk            (clk),
      .rst_n          (rst_n),
      .pc             (pc_f[31:2]),
      .pred_taken     (f_pred_taken),
      .pred_target    (f_pred_target),
      .upd_valid      (bp_upd_valid),
      .upd_pc         (bp_upd_pc),
      .upd_is_br      (bp_upd_is_br),
      .upd_taken      (bp_upd_taken),
      .upd_target     (bp_upd_target),
      .upd_pred_taken (bp_upd_pred_taken)
    );
  end else begin : g_no_bpred
    assign f_pred_taken  = 1'b0;
    assign f_pred_target = '0;
    /* verilator lint_off UNUSEDSIGNAL */
    logic unused_bp;
    assign unused_bp = ^{bp_upd_valid, bp_upd_is_br, bp_upd_taken, bp_upd_pred_taken,
                         bp_upd_pc, bp_upd_target};
    /* verilator lint_on UNUSEDSIGNAL */
  end

  assign f_pred_npc = f_pred_taken ? f_pred_target : pc_f + 32'd4;

  always_comb begin
    if (redirect_m)                pc_next = target_m;
    else if (redirect_e)           pc_next = target_e;
    else if (hold_f || !f_valid)   pc_next = pc_f;
    else                           pc_next = f_pred_npc;
  end

  assign imem_addr = pc_next;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc_f    <= RESET_PC;
      f_valid <= 1'b0;
    end else begin
      pc_f    <= pc_next;
      f_valid <= 1'b1;
    end
  end

  // ==========================================================================
  // IF/ID
  // ==========================================================================
  logic        d_valid;
  logic [31:0] d_pc, d_instr;
  logic        d_pred_taken;
  logic [31:0] d_pred_npc;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      d_valid      <= 1'b0;
      d_pc         <= '0;
      d_instr      <= '0;
      d_pred_taken <= 1'b0;
      d_pred_npc   <= '0;
    end else if (redirect_m || redirect_e) begin
      d_valid <= 1'b0;
    end else if (!hold_d) begin
      d_valid      <= f_valid;
      d_pc         <= pc_f;
      d_instr      <= imem_rdata;
      d_pred_taken <= f_pred_taken;
      d_pred_npc   <= f_pred_npc;
    end
  end

  // ==========================================================================
  // ID
  // ==========================================================================
  ctrl_t       d_ctrl;
  logic [31:0] d_rs1_val, d_rs2_val;
  logic        d_exc;
  logic [4:0]  d_cause;
  logic [31:0] d_tval;

  // WB write port (driven in the WB section)
  logic        w_rf_we;
  logic [4:0]  w_rd;
  logic [31:0] w_result;

  rv_decoder u_decoder (
    .instr (d_instr),
    .ctrl  (d_ctrl)
  );

  rv_regfile u_regfile (
    .clk    (clk),
    .rst_n  (rst_n),
    .raddr1 (d_ctrl.rs1),
    .rdata1 (d_rs1_val),
    .raddr2 (d_ctrl.rs2),
    .rdata2 (d_rs2_val),
    .we     (w_rf_we),
    .waddr  (w_rd),
    .wdata  (w_result)
  );

  always_comb begin
    d_exc   = d_ctrl.illegal || d_ctrl.ecall || d_ctrl.ebreak;
    d_cause = CAUSE_ILLEGAL_INSN;
    d_tval  = d_instr;
    if (d_ctrl.ecall) begin
      d_cause = CAUSE_ECALL_M;
      d_tval  = '0;
    end else if (d_ctrl.ebreak) begin
      d_cause = CAUSE_BREAKPOINT;
      d_tval  = d_pc;
    end
  end

  // ==========================================================================
  // ID/EX
  // ==========================================================================
  logic        e_valid;
  logic [31:0] e_pc, e_instr;
  ctrl_t       e_ctrl;
  logic [31:0] e_rs1_val, e_rs2_val;
  logic        e_exc_in;
  logic [4:0]  e_cause_in;
  logic [31:0] e_tval_in;
  logic [31:0] e_rs1_fwd, e_rs2_fwd;
  logic        e_pred_taken;
  logic [31:0] e_pred_npc;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      e_pred_taken <= 1'b0;
      e_pred_npc   <= '0;
      e_valid    <= 1'b0;
      e_pc       <= '0;
      e_instr    <= '0;
      e_ctrl     <= '0;
      e_rs1_val  <= '0;
      e_rs2_val  <= '0;
      e_exc_in   <= 1'b0;
      e_cause_in <= '0;
      e_tval_in  <= '0;
    end else if (redirect_m || redirect_e) begin
      e_valid <= 1'b0;
    end else if (hold_e) begin
      // While EX waits, older results leave MEM/WB; keep the forwarded
      // operand values so they are not lost.
      e_rs1_val <= e_rs1_fwd;
      e_rs2_val <= e_rs2_fwd;
    end else if (hold_d) begin
      e_valid <= 1'b0;                       // bubble behind a load-use stall
    end else begin
      e_pred_taken <= d_pred_taken;
      e_pred_npc   <= d_pred_npc;
      e_valid    <= d_valid;
      e_pc       <= d_pc;
      e_instr    <= d_instr;
      e_ctrl     <= d_ctrl;
      e_rs1_val  <= d_rs1_val;
      e_rs2_val  <= d_rs2_val;
      e_exc_in   <= d_exc;
      e_cause_in <= d_cause;
      e_tval_in  <= d_tval;
    end
  end

  // ==========================================================================
  // EX
  // ==========================================================================
  // EX/MEM state used for forwarding (declared here, driven below)
  logic        m_valid;
  // The full decoded bundle is carried into MEM for simplicity; MEM reads only
  // some fields and synthesis removes the rest.
  /* verilator lint_off UNUSEDSIGNAL */
  ctrl_t       m_ctrl;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] m_exres;
  logic        w_valid;

  function automatic logic [31:0] fwd(input logic [4:0] rs, input logic [31:0] val,
                                      input logic m_hit, input logic [31:0] m_val,
                                      input logic w_hit, input logic [31:0] w_val);
    if (rs == 5'd0) return 32'd0;
    if (m_hit)      return m_val;
    if (w_hit)      return w_val;
    return val;
  endfunction

  logic m_fwd1, m_fwd2, w_fwd1, w_fwd2;
  assign m_fwd1 = m_valid && m_ctrl.rd_we && (m_ctrl.rd == e_ctrl.rs1);
  assign m_fwd2 = m_valid && m_ctrl.rd_we && (m_ctrl.rd == e_ctrl.rs2);
  assign w_fwd1 = w_rf_we && (w_rd == e_ctrl.rs1);
  assign w_fwd2 = w_rf_we && (w_rd == e_ctrl.rs2);

  assign e_rs1_fwd = fwd(e_ctrl.rs1, e_rs1_val, m_fwd1, m_exres, w_fwd1, w_result);
  assign e_rs2_fwd = fwd(e_ctrl.rs2, e_rs2_val, m_fwd2, m_exres, w_fwd2, w_result);

  // ALU
  logic [31:0] alu_a, alu_b, alu_y;
  always_comb begin
    unique case (e_ctrl.op_a_sel)
      OPA_PC:   alu_a = e_pc;
      OPA_ZERO: alu_a = '0;
      default:  alu_a = e_rs1_fwd;
    endcase
    alu_b = (e_ctrl.op_b_sel == OPB_RS2) ? e_rs2_fwd : e_ctrl.imm;
  end

  rv_alu u_alu (
    .op (e_ctrl.alu_op),
    .a  (alu_a),
    .b  (alu_b),
    .y  (alu_y)
  );

  // Branches and jumps
  logic        br_taken, jump_taken;
  logic [31:0] jump_target, e_pc4, e_next_pc;

  rv_branch u_branch (
    .op    (e_ctrl.br_op),
    .a     (e_rs1_fwd),
    .b     (e_rs2_fwd),
    .taken (br_taken)
  );

  assign e_pc4       = e_pc + 32'd4;
  assign jump_target = e_ctrl.jalr ? ((e_rs1_fwd + e_ctrl.imm) & ~32'd1)
                                   : (e_pc + e_ctrl.imm);
  assign jump_taken  = e_ctrl.jal || e_ctrl.jalr || br_taken;
  assign e_next_pc   = jump_taken ? jump_target : e_pc4;

  // Loads and stores
  logic [3:0]  e_be;
  logic [31:0] e_wdata;
  logic        e_mem_misaligned;
  logic        e_mem_op;

  assign e_mem_op = e_ctrl.mem_read || e_ctrl.mem_write;

  rv_store_align u_store_align (
    .addr       (alu_y[1:0]),
    .size       (e_ctrl.mem_size),
    .store_data (e_rs2_fwd),
    .be         (e_be),
    .wdata      (e_wdata),
    .misaligned (e_mem_misaligned)
  );

  // Exceptions raised in EX
  logic        e_misfetch;
  logic        e_exc;
  logic [4:0]  e_cause;
  logic [31:0] e_tval;

  assign e_misfetch = jump_taken && jump_target[1];

  always_comb begin
    e_exc   = e_exc_in;
    e_cause = e_cause_in;
    e_tval  = e_tval_in;
    if (!e_exc_in) begin
      if (e_misfetch) begin
        e_exc   = 1'b1;
        e_cause = CAUSE_MISALIGNED_FETCH;
        e_tval  = jump_target;
      end else if (e_mem_op && e_mem_misaligned) begin
        e_exc   = 1'b1;
        e_cause = e_ctrl.mem_write ? CAUSE_MISALIGNED_STORE : CAUSE_MISALIGNED_LOAD;
        e_tval  = alu_y;
      end
    end
  end

  // Redirect from EX when the real next PC differs from the one predicted
  // in IF (FENCE.I always refetches the next instruction).
  logic e_mispredict, e_redirect_raw, e_fire, e_is_cf;
  assign e_mispredict   = (e_next_pc != e_pred_npc);
  assign e_redirect_raw = e_valid && !e_exc && (e_mispredict || e_ctrl.fence_i);
  assign redirect_e     = e_redirect_raw && !hold_e && !redirect_m;
  assign target_e       = e_next_pc;
  assign fence_i        = redirect_e && e_ctrl.fence_i;

  // EX hands the instruction to MEM this cycle (not killed, not trapping)
  assign e_fire  = e_valid && !e_exc && !hold_e && !redirect_m;
  assign e_is_cf = (e_ctrl.br_op != BR_NONE) || e_ctrl.jal || e_ctrl.jalr;

  assign bp_upd_valid      = e_fire;
  assign bp_upd_pc         = e_pc[31:2];
  assign bp_upd_is_br      = (e_ctrl.br_op != BR_NONE);
  assign bp_upd_taken      = jump_taken;
  assign bp_upd_target     = jump_target[31:2];
  assign bp_upd_pred_taken = e_pred_taken;

  // Data memory request (sent at the end of EX, only if EX advances and
  // nothing older is trapping).
  assign dmem_req   = e_valid && e_mem_op && !e_exc && !hold_e && !redirect_m;
  assign dmem_we    = e_ctrl.mem_write;
  assign dmem_be    = e_be;
  assign dmem_addr  = alu_y;
  assign dmem_wdata = e_wdata;

  // Multiply (stage 1 here, stage 2 in MEM). Only a multiply in EX drives
  // the multiplier's inputs and loads its product registers (low power:
  // operand isolation, and an enable the synthesis turns into clock gating).
  logic [31:0] mul_result;
  logic        e_is_mul;

  assign e_is_mul = e_valid && e_ctrl.md_en && !e_ctrl.md_op[2];

  rv_mul u_mul (
    .clk    (clk),
    .rst_n  (rst_n),
    .en     (!hold_m),
    .valid  (e_is_mul),
    .op     (e_ctrl.md_op),
    .a      (e_rs1_fwd),
    .b      (e_rs2_fwd),
    .result (mul_result)
  );

  // Divide
  logic        e_is_div;
  logic        div_busy, div_done, div_start, div_ack;
  logic [31:0] div_result;

  assign e_is_div  = e_valid && e_ctrl.md_en && e_ctrl.md_op[2];
  assign div_start = e_is_div && !div_busy && !div_done && !redirect_m;
  assign div_stall = e_is_div && !div_done;
  assign div_ack   = e_is_div && div_done && !freeze;

  rv_div u_div (
    .clk    (clk),
    .rst_n  (rst_n),
    .start  (div_start),
    .kill   (redirect_m),
    .ack    (div_ack),
    .op     (e_ctrl.md_op),
    .a      (e_rs1_fwd),
    .b      (e_rs2_fwd),
    .busy   (div_busy),
    .done   (div_done),
    .result (div_result)
  );

  // Result produced in EX (ALU, link address, divider)
  logic [31:0] e_exres;
  always_comb begin
    unique case (e_ctrl.wb_sel)
      WB_PC4:  e_exres = e_pc4;
      WB_DIV:  e_exres = div_result;
      default: e_exres = alu_y;
    endcase
  end

  // ==========================================================================
  // EX/MEM
  // ==========================================================================
  logic [31:0] m_pc, m_instr;
  logic [31:0] m_rs1_val, m_rs2_val;
  logic [31:0] m_addr;
  logic [3:0]  m_be;
  logic [31:0] m_wdata;
  logic [31:0] m_next_pc;
  logic [31:0] m_csr_src;
  logic        m_exc_in;
  logic [4:0]  m_cause_in;
  logic [31:0] m_tval_in;
  logic        m_mispredict, m_is_cf;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_mispredict <= 1'b0;
      m_is_cf      <= 1'b0;
      m_valid    <= 1'b0;
      m_pc       <= '0;
      m_instr    <= '0;
      m_ctrl     <= '0;
      m_exres    <= '0;
      m_rs1_val  <= '0;
      m_rs2_val  <= '0;
      m_addr     <= '0;
      m_be       <= '0;
      m_wdata    <= '0;
      m_next_pc  <= '0;
      m_csr_src  <= '0;
      m_exc_in   <= 1'b0;
      m_cause_in <= '0;
      m_tval_in  <= '0;
    end else if (redirect_m) begin
      m_valid <= 1'b0;
    end else if (hold_m) begin
      // hold
    end else if (hold_e) begin
      m_valid <= 1'b0;                       // bubble behind a divide
    end else begin
      m_mispredict <= e_mispredict && e_is_cf;
      m_is_cf      <= e_is_cf;
      m_valid    <= e_valid;
      m_pc       <= e_pc;
      m_instr    <= e_instr;
      m_ctrl     <= e_ctrl;
      m_exres    <= e_exres;
      m_rs1_val  <= e_rs1_fwd;
      m_rs2_val  <= e_rs2_fwd;
      m_addr     <= alu_y;
      m_be       <= e_be;
      m_wdata    <= e_wdata;
      m_next_pc  <= e_ctrl.fence_i ? e_pc4 : e_next_pc;
      m_csr_src  <= e_ctrl.csr_imm ? e_ctrl.imm : e_rs1_fwd;
      m_exc_in   <= e_exc;
      m_cause_in <= e_cause;
      m_tval_in  <= e_tval;
    end
  end

  // ==========================================================================
  // MEM (commit point)
  // ==========================================================================
  logic [31:0] m_load_data;

  rv_load_align u_load_align (
    .offset      (m_addr[1:0]),
    .size        (m_ctrl.mem_size),
    .is_unsigned (m_ctrl.mem_unsigned),
    .rdata       (dmem_rdata),
    .load_data   (m_load_data)
  );

  logic        csr_valid, csr_illegal;
  logic [31:0] csr_rdata, trap_vector, mepc_val;
  logic        m_commit, m_exc, trap_take, mret_take;
  logic [4:0]  m_cause;
  logic [31:0] m_tval;

  assign csr_valid = m_valid && (m_ctrl.csr_op != CSR_NONE) && !m_exc_in;
  assign m_commit  = m_valid && !hold_m;

  always_comb begin
    m_exc   = m_exc_in || csr_illegal;
    m_cause = m_exc_in ? m_cause_in : CAUSE_ILLEGAL_INSN;
    m_tval  = m_exc_in ? m_tval_in  : m_instr;
  end

  assign trap_take  = m_commit && m_exc;
  assign mret_take  = m_commit && !m_exc && m_ctrl.mret;
  assign redirect_m = trap_take || mret_take;
  assign target_m   = trap_take ? trap_vector : mepc_val;

  rv_csr u_csr (
    .clk         (clk),
    .rst_n       (rst_n),
    .csr_valid   (csr_valid),
    .csr_op      (m_ctrl.csr_op),
    .csr_addr    (m_ctrl.csr_addr),
    .csr_wr      (m_ctrl.csr_wr),
    .csr_src     (m_csr_src),
    .csr_commit  (m_commit),
    .csr_rdata   (csr_rdata),
    .csr_illegal (csr_illegal),
    .trap_take   (trap_take),
    .trap_cause  (m_cause),
    .trap_pc     (m_pc[31:2]),
    .trap_tval   (m_tval),
    .mret_take   (mret_take),
    .trap_vector (trap_vector),
    .mepc_out    (mepc_val),
    .instret_inc (m_commit && !m_exc),
    .hpm_inc     ({ev_dcache_miss, ev_icache_miss,
                   m_commit && !m_exc && m_is_cf,
                   m_commit && !m_exc && m_mispredict})
  );

  logic [31:0] m_result;
  always_comb begin
    unique case (m_ctrl.wb_sel)
      WB_MEM:  m_result = m_load_data;
      WB_MUL:  m_result = mul_result;
      WB_CSR:  m_result = csr_rdata;
      default: m_result = m_exres;
    endcase
  end

  // ==========================================================================
  // MEM/WB (never stalls: if MEM holds, WB receives a bubble)
  // ==========================================================================
  logic        w_rd_we, w_trap;
  logic [31:0] w_pc, w_instr, w_next_pc;
  logic [4:0]  w_rs1, w_rs2;
  logic [31:0] w_rs1_val, w_rs2_val;
  logic [31:0] w_mem_addr, w_mem_rdata, w_mem_wdata;
  logic [3:0]  w_mem_rmask, w_mem_wmask;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      w_valid     <= 1'b0;
      w_rd_we     <= 1'b0;
      w_rd        <= '0;
      w_result    <= '0;
      w_trap      <= 1'b0;
      w_pc        <= '0;
      w_instr     <= '0;
      w_next_pc   <= '0;
      w_rs1       <= '0;
      w_rs2       <= '0;
      w_rs1_val   <= '0;
      w_rs2_val   <= '0;
      w_mem_addr  <= '0;
      w_mem_rdata <= '0;
      w_mem_wdata <= '0;
      w_mem_rmask <= '0;
      w_mem_wmask <= '0;
    end else begin
      w_valid     <= m_commit;
      w_rd_we     <= m_commit && m_ctrl.rd_we && !m_exc;
      w_rd        <= m_ctrl.rd;
      w_result    <= m_result;
      w_trap      <= m_exc;
      w_pc        <= m_pc;
      w_instr     <= m_instr;
      w_next_pc   <= trap_take ? trap_vector : (mret_take ? mepc_val : m_next_pc);
      w_rs1       <= m_ctrl.use_rs1 ? m_ctrl.rs1 : 5'd0;
      w_rs2       <= m_ctrl.use_rs2 ? m_ctrl.rs2 : 5'd0;
      w_rs1_val   <= m_ctrl.use_rs1 ? m_rs1_val : 32'd0;
      w_rs2_val   <= m_ctrl.use_rs2 ? m_rs2_val : 32'd0;
      w_mem_addr  <= {m_addr[31:2], 2'b00};
      w_mem_rdata <= dmem_rdata;
      w_mem_wdata <= m_wdata;
      w_mem_rmask <= (m_ctrl.mem_read  && !m_exc) ? m_be : 4'b0;
      w_mem_wmask <= (m_ctrl.mem_write && !m_exc) ? m_be : 4'b0;
    end
  end

  // ==========================================================================
  // WB
  // ==========================================================================
  assign w_rf_we = w_valid && w_rd_we;

  // ==========================================================================
  // Hazard detection
  // ==========================================================================
  logic e_late;
  assign e_late = (e_ctrl.wb_sel == WB_MEM) || (e_ctrl.wb_sel == WB_MUL) ||
                  (e_ctrl.wb_sel == WB_CSR);

  assign load_use = d_valid && e_valid && e_ctrl.rd_we && e_late &&
                    ((d_ctrl.use_rs1 && d_ctrl.rs1 == e_ctrl.rd) ||
                     (d_ctrl.use_rs2 && d_ctrl.rs2 == e_ctrl.rd));

  // ==========================================================================
  // RVFI
  // ==========================================================================
  logic        after_trap;
  logic [63:0] order_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      after_trap <= 1'b0;
      order_q    <= '0;
    end else if (w_valid) begin
      after_trap <= w_trap;
      order_q    <= order_q + 64'd1;
    end
  end

  assign rvfi_valid     = w_valid;
  assign rvfi_order     = order_q;
  assign rvfi_insn      = w_instr;
  assign rvfi_trap      = w_trap;
  assign rvfi_halt      = 1'b0;
  assign rvfi_intr      = after_trap;
  assign rvfi_mode      = 2'd3;
  assign rvfi_ixl       = 2'd1;
  assign rvfi_rs1_addr  = w_rs1;
  assign rvfi_rs2_addr  = w_rs2;
  assign rvfi_rs1_rdata = w_rs1_val;
  assign rvfi_rs2_rdata = w_rs2_val;
  assign rvfi_rd_addr   = w_rd_we ? w_rd : 5'd0;
  assign rvfi_rd_wdata  = w_rd_we ? w_result : 32'd0;
  assign rvfi_pc_rdata  = w_pc;
  assign rvfi_pc_wdata  = w_next_pc;
  assign rvfi_mem_addr  = w_mem_addr;
  assign rvfi_mem_rmask = w_mem_rmask;
  assign rvfi_mem_wmask = w_mem_wmask;
  assign rvfi_mem_rdata = w_mem_rdata;
  assign rvfi_mem_wdata = w_mem_wdata;

endmodule
