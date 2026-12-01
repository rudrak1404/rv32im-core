// rv_icache.sv - direct-mapped instruction cache, 16-byte lines.
//
// Core side, the same protocol as the instruction TCM: the core presents
// imem_addr every cycle and gets the word one cycle later, unless stall
// (imem_wait) is high; while it is high the core keeps the address stable.
//
// The address is registered; the lookup reads the valid bits, tags and data
// (flip-flop arrays) combinationally with it. On a miss the line is read
// through the bus interface one word at a time (words 0 to 3), written into
// the arrays, and the next cycle looks up again and hits.
//
// FENCE.I (flush) clears every valid bit. The refill that follows sees the
// older stores because the bus interface starts no read while the data
// cache's write buffer still holds a store.

module rv_icache #(
  parameter int SIZE_BYTES = 2048
) (
  input  logic        clk,
  input  logic        rst_n,

  // Core
  input  logic [31:0] addr,
  output logic [31:0] rdata,
  output logic        stall,
  input  logic        flush,
  output logic        miss,          // one pulse per refill (performance counter)

  // Bus interface: hold mem_req and mem_addr until mem_ack (one word)
  output logic        mem_req,
  output logic [31:0] mem_addr,
  input  logic        mem_ack,
  input  logic [31:0] mem_rdata
);

  localparam int LINES = SIZE_BYTES / 16;
  localparam int IW    = $clog2(LINES);
  localparam int TW    = 28 - IW;            // tag: addr[31:4+IW]

  logic [LINES-1:0] valid;
  logic [TW-1:0]    tags [LINES];
  logic [3:0][31:0] data [LINES];

  logic             req_v;                    // low only before the first address
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0]      req_addr;                  // [1:0] unused (word fetches)
  /* verilator lint_on UNUSEDSIGNAL */
  logic             filling;
  logic [1:0]       fill_word;
  logic [31:0]      fill_buf [3];               // words 0-2; word 3 comes from the bus

  logic [IW-1:0]    idx;
  logic             hit, fill_last;

  assign idx       = req_addr[4 +: IW];
  assign hit       = valid[idx] && (tags[idx] == req_addr[31 -: TW]);
  assign rdata     = data[idx][req_addr[3:2]];
  assign miss      = !filling && req_v && !hit;
  assign stall     = filling || miss;
  assign fill_last = filling && mem_ack && (fill_word == 2'd3);

  assign mem_req   = filling;
  assign mem_addr  = {req_addr[31:4], fill_word, 2'b00};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      req_v     <= 1'b0;
      req_addr  <= '0;
      filling   <= 1'b0;
      fill_word <= '0;
      valid     <= '0;
    end else begin
      if (!stall) begin
        req_v    <= 1'b1;
        req_addr <= addr;
      end
      if (miss) begin
        filling   <= 1'b1;
        fill_word <= '0;
      end else if (filling && mem_ack) begin
        fill_word <= fill_word + 2'd1;
        if (fill_last) begin
          filling    <= 1'b0;
          valid[idx] <= 1'b1;
        end
      end
      // FENCE.I only arrives while the core runs, never during a refill.
      if (flush) valid <= '0;
    end
  end

  always_ff @(posedge clk) begin
    if (filling && mem_ack && !fill_last) fill_buf[fill_word] <= mem_rdata;
    if (fill_last) begin
      data[idx] <= {mem_rdata, fill_buf[2], fill_buf[1], fill_buf[0]};
      tags[idx] <= req_addr[31 -: TW];
    end
  end

endmodule
