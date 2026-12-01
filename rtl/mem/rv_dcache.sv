// rv_dcache.sv - direct-mapped, write-through data cache with a write buffer.
//
// Core side, the same protocol as the data TCM: a request (req, we, be,
// addr, lane-aligned wdata) arrives at the end of EX, and during MEM the
// cache returns the load word or holds stall (dmem_wait) high. The core only
// sends a request when stall is low, and it never repeats or cancels one.
// rdata keeps its value until the next request, so the core may hold MEM for
// other reasons and still read it.
//
// Addresses with bit 31 set (0x8000_0000 and up) are cacheable; the rest
// (the console at 0x1000_0000) are not.
//
//   load, cacheable, hit   data the same cycle
//   load, cacheable, miss  stall; read the line (words 0 to 3), write it,
//                          then hit on the next cycle
//   load, uncached         stall; read the one word
//   store                  goes into the write buffer (stall only while it
//                          is full); a hit also updates the line in place.
//                          No allocation on a store miss.
//
// Ordering: the bus interface starts no read while the write buffer holds a
// store, so a refill or uncached load always sees every older store, and a
// load that hits sees older stores because hits are updated in place.

module rv_dcache #(
  parameter int SIZE_BYTES = 2048,
  parameter int WB_DEPTH   = 4
) (
  input  logic        clk,
  input  logic        rst_n,

  // Core
  input  logic        req,
  input  logic        we,
  input  logic [3:0]  be,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        stall,
  output logic        miss,          // one pulse per load refill (performance counter)

  // Bus interface, reads: hold rd_req and rd_addr until rd_ack (one word)
  output logic        rd_req,
  output logic [31:0] rd_addr,
  input  logic        rd_ack,
  input  logic [31:0] rd_data,

  // Bus interface, writes: the oldest write-buffer entry until wr_ack
  output logic        wr_req,
  output logic [31:0] wr_addr,
  output logic [31:0] wr_data,
  output logic [3:0]  wr_strb,
  input  logic        wr_ack
);

  localparam int LINES = SIZE_BYTES / 16;
  localparam int IW    = $clog2(LINES);
  localparam int TW    = 28 - IW;            // tag: addr[31:4+IW]
  localparam int PW    = $clog2(WB_DEPTH);

  logic [LINES-1:0] valid;
  logic [TW-1:0]    tags [LINES];
  logic [3:0][31:0] data [LINES];

  // ---------------------------------------------------------------- request
  logic        p_valid;             // the request in MEM still needs work
  logic        p_we;
  logic [3:0]  p_be;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] p_addr;              // [1:0] unused: the byte lanes are in p_be
  /* verilator lint_on UNUSEDSIGNAL */
  logic [31:0] p_wdata;

  typedef enum logic [1:0] { S_IDLE, S_FILL, S_UNCACHED } state_e;
  state_e      state;
  logic [1:0]  fill_word;
  logic [31:0] fill_buf [3];        // words 0-2; word 3 comes from the bus
  logic [31:0] unc_data;

  logic [IW-1:0] idx;
  logic          cacheable, hit;
  assign idx       = p_addr[4 +: IW];
  assign cacheable = p_addr[31];
  assign hit       = valid[idx] && (tags[idx] == p_addr[31 -: TW]);

  // ---------------------------------------------------------------- write buffer
  logic [29:0] wb_addr [WB_DEPTH];
  logic [31:0] wb_data [WB_DEPTH];
  logic [3:0]  wb_strb [WB_DEPTH];
  logic [PW-1:0] wb_head, wb_tail;
  logic [PW:0]   wb_count;
  logic          wb_full;

  assign wb_full = (wb_count == (PW+1)'(WB_DEPTH));
  assign wr_req  = (wb_count != '0);
  assign wr_addr = {wb_addr[wb_head], 2'b00};
  assign wr_data = wb_data[wb_head];
  assign wr_strb = wb_strb[wb_head];

  // ---------------------------------------------------------------- MEM-cycle decisions
  logic idle, ld_hit, ld_miss, ld_unc, st_go, st_block, fill_last;

  assign idle      = (state == S_IDLE);
  assign ld_hit    = idle && p_valid && !p_we &&  cacheable &&  hit;
  assign ld_miss   = idle && p_valid && !p_we &&  cacheable && !hit;
  assign ld_unc    = idle && p_valid && !p_we && !cacheable;
  assign st_go     = idle && p_valid &&  p_we && !wb_full;
  assign st_block  = idle && p_valid &&  p_we &&  wb_full;
  assign fill_last = (state == S_FILL) && rd_ack && (fill_word == 2'd3);

  assign stall = !idle || ld_miss || ld_unc || st_block;
  assign miss  = ld_miss;
  assign rdata = cacheable ? data[idx][p_addr[3:2]] : unc_data;

  assign rd_req  = !idle;
  assign rd_addr = (state == S_FILL) ? {p_addr[31:4], fill_word, 2'b00}
                                     : {p_addr[31:2], 2'b00};

  // The line after a store hit: the stored bytes merged into the cached line.
  logic [3:0][31:0] st_line;
  always_comb begin
    st_line = data[idx];
    for (int b = 0; b < 4; b++)
      if (p_be[b]) st_line[p_addr[3:2]][8*b +: 8] = p_wdata[8*b +: 8];
  end

  // ---------------------------------------------------------------- state
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      p_valid   <= 1'b0;
      p_we      <= 1'b0;
      p_be      <= '0;
      p_addr    <= '0;
      p_wdata   <= '0;
      state     <= S_IDLE;
      fill_word <= '0;
      unc_data  <= '0;
      valid     <= '0;
      wb_head   <= '0;
      wb_tail   <= '0;
      wb_count  <= '0;
    end else begin
      // Finish the request in MEM
      if (ld_hit || st_go) p_valid <= 1'b0;
      if (ld_miss) begin
        state     <= S_FILL;
        fill_word <= '0;
      end
      if (ld_unc) state <= S_UNCACHED;
      if (state == S_FILL && rd_ack) begin
        fill_word <= fill_word + 2'd1;
        if (fill_last) begin
          state      <= S_IDLE;          // p_valid stays set: the next cycle hits
          valid[idx] <= 1'b1;
        end
      end
      if (state == S_UNCACHED && rd_ack) begin
        state    <= S_IDLE;
        unc_data <= rd_data;
        p_valid  <= 1'b0;
      end

      // A new request (only arrives while stall is low)
      if (req) begin
        p_valid <= 1'b1;
        p_we    <= we;
        p_be    <= be;
        p_addr  <= addr;
        p_wdata <= wdata;
      end

      // Write buffer
      if (st_go)  wb_tail <= wb_tail + 1'b1;
      if (wr_ack) wb_head <= wb_head + 1'b1;
      if (st_go && !wr_ack)      wb_count <= wb_count + 1'b1;
      else if (!st_go && wr_ack) wb_count <= wb_count - 1'b1;
    end
  end

  always_ff @(posedge clk) begin
    if (state == S_FILL && rd_ack && !fill_last) fill_buf[fill_word] <= rd_data;
    if (fill_last) begin
      data[idx] <= {rd_data, fill_buf[2], fill_buf[1], fill_buf[0]};
      tags[idx] <= p_addr[31 -: TW];
    end else if (st_go && cacheable && hit) begin
      data[idx] <= st_line;
    end
    if (st_go) begin
      wb_addr[wb_tail] <= p_addr[31:2];
      wb_data[wb_tail] <= p_wdata;
      wb_strb[wb_tail] <= p_be;
    end
  end

`ifndef SYNTHESIS
  always_ff @(posedge clk) begin
    if (req && stall) $fatal(1, "rv_dcache: request while stalled");
  end
`endif

endmodule
