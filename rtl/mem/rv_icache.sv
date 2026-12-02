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

`ifdef RV_ICACHE_FORMAL
  // ==========================================================================
  // Formal only (make sva, verif/formal/sva/icache_formal.sv).
  //
  // One word address f_a, chosen by the solver and fixed for the run. Its
  // memory value f_mem may change at any time (stores from the data side);
  // a bus read of f_a returns it. f_fresh says f_mem has not changed since
  // the last FENCE.I (or reset). The property (I1) is the FENCE.I contract:
  // while f_fresh, every fetch of f_a returns f_mem. Once memory changes, a
  // fetch may return the old instruction until the next FENCE.I.
  //
  // The helper invariants (H*) make the proof inductive; they live here
  // because open-source Yosys cannot read a submodule's internals from a
  // separate harness.
  // ==========================================================================
  (* anyconst *) logic [29:0] f_a;
  (* anyseq *)   logic        f_change;      // memory at f_a is written ...
  (* anyseq *)   logic [31:0] f_new;         // ... with this value
  logic [31:0] f_mem;
  logic        f_fresh;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)        f_fresh <= 1'b1;
    else if (flush)    f_fresh <= 1'b1;
    else if (f_change) f_fresh <= 1'b0;
  end
  always_ff @(posedge clk) if (f_change) f_mem <= f_new;

  // Memory is changed by stores reaching it through the bus interface. A
  // refill's first read waits until the write buffer has drained, and the
  // core is frozen during the refill, so once the first word has come back
  // memory does not change until the refill ends.
  always_comb if (filling && (fill_word != 2'd0 || mem_ack)) assume (!f_change);
  always_comb if (mem_ack && mem_addr[31:2] == f_a) assume (mem_rdata == f_mem);

  // The address the core presented, as the core sees it: the word comes
  // back in the first cycle after it with stall low.
  logic        f_seen;
  logic [31:0] f_pres;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)      begin f_seen <= 1'b0; f_pres <= '0; end
    else if (!stall) begin f_seen <= 1'b1; f_pres <= addr; end
  end

  // I1: the word delivered this cycle, for the address presented, is right
  always_comb if (rst_n && f_seen && !stall && f_pres[31:2] == f_a && f_fresh)
    assert (rdata == f_mem);

  // ---------------------------------------------------------------- helpers
  logic [IW-1:0] f_idx;
  logic [1:0]    f_word;
  assign f_idx  = f_a[2 +: IW];
  assign f_word = f_a[1:0];

  always_comb if (rst_n) begin
    // H0 the lookup register is the presented address
    assert (req_v == f_seen && req_addr == f_pres);
    if (filling) assert (req_v);
  end

  always_comb if (rst_n && f_fresh) begin
    // H1 since the last FENCE.I every line was filled from memory as it is
    //    now, so a cached copy of f_a holds f_mem
    if (valid[f_idx] && tags[f_idx] == f_a[29 -: TW]) assert (data[f_idx][f_word] == f_mem);
    // H2 a word of f_a's line already read by the refill holds f_mem
    if (filling && req_addr[31:4] == f_a[29:2] && fill_word > f_word)
      assert (fill_buf[f_word] == f_mem);
  end

  // ---------------------------------------------------------------- cover
  logic f_changed;   // memory at f_a changed, then FENCE.I
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)             f_changed <= 1'b0;
    else if (f_change)      f_changed <= 1'b1;
  end
  always_comb if (rst_n) begin
    cover (f_seen && !stall && f_pres[31:2] == f_a && f_fresh && f_changed);  // new code after FENCE.I
    cover (f_seen && !stall && f_pres[31:2] == f_a && !f_fresh);              // stale code before it
  end
`endif

endmodule
