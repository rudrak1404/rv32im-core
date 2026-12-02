// icache_formal.sv - formal harness for rv_icache (make sva).
//
// rv_icache is read with RV_ICACHE_FORMAL defined, which adds its built-in
// model (one symbolic word address, its memory value, which may change at any
// time, and whether it changed since the last FENCE.I) and the helper
// invariants; see the end of rtl/mem/rv_icache.sv. This harness drives the
// cache and states what does not need its internals.
//
// Core side, free: any fetch address in every cycle, held while stall is
// high (the core's contract); FENCE.I (flush) at any time the core is not
// frozen. Bus side, free: read data and when it acknowledges, only while a
// read is asked for.
//
// Proved:
//   I1  FENCE.I contract: while the instruction at the tracked address has
//       not changed in memory since the last FENCE.I, every fetch of it
//       returns the memory value (in rv_icache.sv)
//   I2  the bus address is stable until acknowledged, and a refill reads the
//       four words of the missing line in order
//
// Progress is not proved here (see dcache_formal.sv).
//
// 4-line configuration, plus the full 2 KB size for the unbounded task.

module icache_formal (
  input clk
);
`ifdef ICACHE_FULL_SIZE
  localparam int SIZE = 2048;
`else
  localparam int SIZE = 64;
`endif
  wire rst_n = !$initstate;

  (* anyseq *) wire [31:0] addr;
  (* anyseq *) wire        flush;
  (* anyseq *) wire        mem_ack;
  (* anyseq *) wire [31:0] mem_rdata;

  wire [31:0] rdata, mem_addr;
  wire        stall, miss, mem_req;

  rv_icache #(.SIZE_BYTES(SIZE)) dut (
    .clk (clk), .rst_n (rst_n),
    .addr (addr), .rdata (rdata), .stall (stall), .flush (flush), .miss (miss),
    .mem_req (mem_req), .mem_addr (mem_addr), .mem_ack (mem_ack), .mem_rdata (mem_rdata)
  );

  // ------------------------------------------------------------------ core
  // The address presented while stalled is held; FENCE.I only while the
  // pipeline moves (the core is frozen whenever stall is high).
  reg [31:0] addr_q = 0;
  always @(posedge clk) if (!stall) addr_q <= addr;
  always @* if (rst_n) begin
    if (stall) assume (addr == addr_q);
    if (stall) assume (!flush);
  end

  // ------------------------------------------------------------------ bus
  always @* if (rst_n && !mem_req) assume (!mem_ack);

  // ------------------------------------------------------------------ I2
  always @(posedge clk) if (rst_n && $past(rst_n)) begin
    if ($past(mem_req && !mem_ack)) assert (mem_req && mem_addr == $past(mem_addr));
    if ($past(mem_req && mem_ack) && mem_req)
      assert (mem_addr == $past(mem_addr) + 4 && mem_addr[3:2] != 2'd0);
    if (mem_req && !$past(mem_req)) assert (mem_addr[3:2] == 2'd0 && mem_addr[31:4] == addr_q[31:4]);
  end

  // ------------------------------------------------------------------ cover
  reg flushed = 0;                  // a FENCE.I happened
  always @(posedge clk) if (flush) flushed <= 1;
  always @* if (rst_n) cover (flushed && miss);   // a refill after FENCE.I
endmodule
