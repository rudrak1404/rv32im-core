// rv_csr.sv - machine-mode CSR file, trap entry and MRET (MEM stage).
//
// MEM is the commit point of the pipeline. CSR reads and writes, trap entry
// and MRET all happen here, in program order, so CSR accesses need no extra
// hazard logic and every exception is precise.
//
// Implemented: mstatus (MIE, MPIE; MPP reads as M), mstatush, misa (read-only),
// mie, mip (reads 0, no interrupt sources), mtvec (direct or vectored mode),
// mcountinhibit (CY, IR), mscratch, mepc, mcause, mtval, mcycle[h],
// minstret[h], the read-only cycle[h]/instret[h] shadows, the read-only ID
// registers and the hardware performance monitor:
//   mhpmcounter3[h]  branch/jump mispredictions   (mhpmevent3 reads 1)
//   mhpmcounter4[h]  branches and jumps retired   (mhpmevent4 reads 2)
//   mhpmcounter5[h]  instruction cache misses     (mhpmevent5 reads 3)
//   mhpmcounter6[h]  data cache load misses       (mhpmevent6 reads 4)
//   mhpmcounter7-31[h] and mhpmevent7-31 read 0. The events are fixed:
//   mhpmevent ignores writes, and the counters cannot be inhibited
//   (mcountinhibit bits 3-31 read 0), as allowed for WARL fields.
// Any other address, or a write to a read-only CSR, is an illegal instruction.

module rv_csr
  import rv_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // CSR instruction in MEM (only when it is not already excepting)
  input  logic        csr_valid,
  input  csr_op_e     csr_op,
  input  logic [11:0] csr_addr,
  input  logic        csr_wr,      // the instruction writes the CSR
  input  logic [31:0] csr_src,     // rs1 value or zero-extended uimm
  input  logic        csr_commit,  // the instruction leaves MEM this cycle
  output logic [31:0] csr_rdata,
  output logic        csr_illegal,

  // Trap entry and return (already qualified by the pipeline)
  input  logic        trap_take,
  input  logic [4:0]  trap_cause,
  input  logic [31:2] trap_pc,
  input  logic [31:0] trap_tval,
  input  logic        mret_take,
  output logic [31:0] trap_vector,
  output logic [31:0] mepc_out,

  // Counters
  input  logic        instret_inc,
  input  logic [3:0]  hpm_inc       // events for mhpmcounter6..3
);

  // State
  logic        mstatus_mie, mstatus_mpie;
  logic [31:0] mie_q;
  logic [31:0] mtvec_q;
  logic [31:0] mscratch_q;
  logic [31:2] mepc_q;
  logic [31:0] mcause_q;
  logic [31:0] mtval_q;
  logic [63:0] mcycle_q;
  logic [63:0] minstret_q;
  logic        inhibit_cy, inhibit_ir;   // mcountinhibit bits 0 and 2
  logic [3:0][63:0] hpm_q;               // mhpmcounter6..3

  localparam logic [31:0] MIE_MASK = 32'h0000_0888;  // MSIE, MTIE, MEIE

  logic [31:0] mstatus_value;
  assign mstatus_value = {19'b0, 2'b11, 3'b0, mstatus_mpie, 3'b0, mstatus_mie, 3'b0};

  // ---------------------------------------------------------------- read
  logic        exists, read_only;
  logic [31:0] old_value;

  // Hardware performance monitor: 0xB03-0xB1F, 0xB83-0xB9F, 0x323-0x33F
  logic [4:0]  hpm_n;
  logic        hpm_impl;      // counters 3-6 exist
  logic [1:0]  hpm_k;         // index into hpm_q
  logic        is_hpmcounter, is_hpmcounterh, is_hpmevent;

  assign hpm_n          = csr_addr[4:0];
  assign hpm_impl       = (hpm_n >= 5'd3) && (hpm_n <= 5'd6);
  assign hpm_k          = 2'(hpm_n - 5'd3);
  assign is_hpmcounter  = (csr_addr[11:5] == 7'b1011_000) && (hpm_n >= 5'd3);
  assign is_hpmcounterh = (csr_addr[11:5] == 7'b1011_100) && (hpm_n >= 5'd3);
  assign is_hpmevent    = (csr_addr[11:5] == 7'b0011_001) && (hpm_n >= 5'd3);

  always_comb begin
    exists    = 1'b1;
    old_value = '0;
    unique case (csr_addr)
      CSR_MSTATUS:   old_value = mstatus_value;
      CSR_MSTATUSH:  old_value = '0;
      CSR_MCOUNTINHIBIT: old_value = {29'b0, inhibit_ir, 1'b0, inhibit_cy};
      CSR_MISA:      old_value = MISA_VALUE;
      CSR_MIE:       old_value = mie_q;
      CSR_MIP:       old_value = '0;
      CSR_MTVEC:     old_value = mtvec_q;
      CSR_MSCRATCH:  old_value = mscratch_q;
      CSR_MEPC:      old_value = {mepc_q, 2'b00};
      CSR_MCAUSE:    old_value = mcause_q;
      CSR_MTVAL:     old_value = mtval_q;
      CSR_MCYCLE,
      CSR_CYCLE:     old_value = mcycle_q[31:0];
      CSR_MCYCLEH,
      CSR_CYCLEH:    old_value = mcycle_q[63:32];
      CSR_MINSTRET,
      CSR_INSTRET:   old_value = minstret_q[31:0];
      CSR_MINSTRETH,
      CSR_INSTRETH:  old_value = minstret_q[63:32];
      CSR_MVENDORID,
      CSR_MARCHID,
      CSR_MIMPID,
      CSR_MHARTID,
      12'hF15:       old_value = '0;             // mconfigptr
      default:       exists = 1'b0;
    endcase
    if (is_hpmcounter || is_hpmcounterh || is_hpmevent) begin
      exists = 1'b1;
      if (!hpm_impl)           old_value = '0;
      else if (is_hpmcounter)  old_value = hpm_q[hpm_k][31:0];
      else if (is_hpmcounterh) old_value = hpm_q[hpm_k][63:32];
      else                     old_value = {29'b0, 3'(hpm_n - 5'd2)};   // event id
    end
  end

  assign read_only   = (csr_addr[11:10] == 2'b11);
  assign csr_illegal = csr_valid && (!exists || (read_only && csr_wr));
  assign csr_rdata   = old_value;

  // ---------------------------------------------------------------- write
  logic [31:0] new_value;
  always_comb begin
    unique case (csr_op)
      CSR_RW:  new_value = csr_src;
      CSR_RS:  new_value = old_value | csr_src;
      CSR_RC:  new_value = old_value & ~csr_src;
      default: new_value = old_value;
    endcase
  end

  logic do_write;
  assign do_write = csr_valid && csr_wr && csr_commit && !csr_illegal;

  // Counters. A write replaces the increment for that cycle and leaves the
  // other half untouched (no carry), as in Spike.
  logic [63:0] mcycle_next, minstret_next;
  logic [3:0][63:0] hpm_next;
  always_comb begin
    for (int k = 0; k < 4; k++) begin
      hpm_next[k] = hpm_q[k] + {63'd0, hpm_inc[k]};
      if (do_write && hpm_impl && hpm_k == 2'(k)) begin
        if (is_hpmcounter)  hpm_next[k] = {hpm_q[k][63:32], new_value};
        if (is_hpmcounterh) hpm_next[k] = {new_value, hpm_q[k][31:0]};
      end
    end

    mcycle_next   = mcycle_q + {63'd0, !inhibit_cy};
    minstret_next = minstret_q + {63'd0, instret_inc && !inhibit_ir};
    if (do_write) begin
      unique case (csr_addr)
        CSR_MCYCLE:    mcycle_next   = {mcycle_q[63:32], new_value};
        CSR_MCYCLEH:   mcycle_next   = {new_value, mcycle_q[31:0]};
        CSR_MINSTRET:  minstret_next = {minstret_q[63:32], new_value};
        CSR_MINSTRETH: minstret_next = {new_value, minstret_q[31:0]};
        default: ;
      endcase
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mstatus_mie  <= 1'b0;
      mstatus_mpie <= 1'b0;
      mie_q        <= '0;
      mtvec_q      <= '0;
      mscratch_q   <= '0;
      mepc_q       <= '0;
      mcause_q     <= '0;
      mtval_q      <= '0;
      mcycle_q     <= '0;
      minstret_q   <= '0;
      hpm_q        <= '0;
      inhibit_cy   <= 1'b0;
      inhibit_ir   <= 1'b0;
    end else begin
      mcycle_q   <= mcycle_next;
      minstret_q <= minstret_next;
      hpm_q      <= hpm_next;

      if (trap_take) begin
        mepc_q       <= trap_pc;
        mcause_q     <= {27'b0, trap_cause};
        mtval_q      <= trap_tval;
        mstatus_mpie <= mstatus_mie;
        mstatus_mie  <= 1'b0;
      end else if (mret_take) begin
        mstatus_mie  <= mstatus_mpie;
        mstatus_mpie <= 1'b1;
      end else if (do_write) begin
        unique case (csr_addr)
          CSR_MSTATUS: begin
            mstatus_mie  <= new_value[3];
            mstatus_mpie <= new_value[7];
          end
          CSR_MIE:       mie_q          <= new_value & MIE_MASK;
          CSR_MTVEC:     mtvec_q        <= {new_value[31:2], 1'b0, new_value[0]};
          CSR_MSCRATCH:  mscratch_q     <= new_value;
          CSR_MEPC:      mepc_q         <= new_value[31:2];
          CSR_MCAUSE:    mcause_q       <= new_value;
          CSR_MTVAL:     mtval_q        <= new_value;
          CSR_MCOUNTINHIBIT: begin
            inhibit_cy <= new_value[0];
            inhibit_ir <= new_value[2];
          end
          default: ;   // counters above; misa, mip, mstatush ignore writes
        endcase
      end
    end
  end

  // Exceptions always use the base address, in both mtvec modes.
  assign trap_vector = {mtvec_q[31:2], 2'b00};
  assign mepc_out    = {mepc_q, 2'b00};

endmodule
