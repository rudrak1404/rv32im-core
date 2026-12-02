// dcache_formal.sv - formal harness for rv_dcache (make sva).
//
// rv_dcache is read with RV_DCACHE_FORMAL defined, which adds its built-in
// data-integrity model (one symbolic word address f_a, its program-order
// value and its memory value) and the helper invariants that make the
// proof inductive; see the end of rtl/mem/rv_dcache.sv. This harness drives
// the cache and states everything that does not need its internals.
//
// Core side, free: any sequence of loads and stores, cacheable or not, any
// byte enables, never a request while stall is high (the core's contract).
// Bus side, free: read data, and when the bus acknowledges. Assumed: the bus
// answers only what is asked, and no read completes while the write buffer
// holds a store (the ordering rule that rv_axi_master proves, P4 in
// axi_master_formal.sv).
//
// Proved:
//   D1  every load of f_a returns its program-order value: hit, refill or
//       uncached, after any mix of stores, evictions and buffered writes
//       (in rv_dcache.sv)
//   D2  the bus requests stay stable until acknowledged (read address; the
//       write buffer's head entry)
//   D3  no store is lost or duplicated: stores accepted = writes acknowledged
//       + entries still buffered, and the buffer never overflows
//       (in rv_dcache.sv)
//
// Progress (a request is eventually served) is not proved here: PDR did not
// converge on it in 15 minutes. It is covered by the AXI master's progress
// proof, riscv-formal's liveness check on the core, and every simulation
// run with random bus stalls.
//
// The configuration is 4 lines (64 bytes): the properties do not depend on
// the size (f_a's index and tag are symbolic), and a small state keeps the
// proof quick.

module dcache_formal (
  input clk
);
  localparam int WB_DEPTH = 4;
`ifdef DCACHE_FULL_SIZE
  localparam int SIZE = 2048;        // the size used in rv_top
`else
  localparam int SIZE = 64;          // 4 lines
`endif
  wire rst_n = !$initstate;

  (* anyseq *) wire        req, we;
  (* anyseq *) wire [3:0]  be;
  (* anyseq *) wire [31:0] addr, wdata;
  (* anyseq *) wire        rd_ack, wr_ack;
  (* anyseq *) wire [31:0] rd_data;

  wire [31:0] rdata;
  wire        stall, miss, rd_req, wr_req;
  wire [31:0] rd_addr, wr_addr, wr_data;
  wire [3:0]  wr_strb;

  rv_dcache #(.SIZE_BYTES(SIZE), .WB_DEPTH(WB_DEPTH)) dut (
    .clk (clk), .rst_n (rst_n),
    .req (req), .we (we), .be (be), .addr (addr), .wdata (wdata),
    .rdata (rdata), .stall (stall), .miss (miss),
    .rd_req (rd_req), .rd_addr (rd_addr), .rd_ack (rd_ack), .rd_data (rd_data),
    .wr_req (wr_req), .wr_addr (wr_addr), .wr_data (wr_data), .wr_strb (wr_strb),
    .wr_ack (wr_ack)
  );

  // ------------------------------------------------------------------ core
  always @* if (rst_n) assume (!(req && stall));

  // The request in MEM, as the core sees it.
  reg  pend = 0, pwe = 0;
  wire done = pend && !stall;
  always @(posedge clk) begin
    if (!rst_n)        pend <= 0;
    else if (req)      begin pend <= 1; pwe <= we; end
    else if (done)     pend <= 0;
  end

  // ------------------------------------------------------------------ bus
  always @* if (rst_n) begin
    if (!rd_req) assume (!rd_ack);
    if (!wr_req) assume (!wr_ack);
    assume (!(rd_ack && wr_req));
  end

  // ------------------------------------------------------------------ D2
  always @(posedge clk) if (rst_n && $past(rst_n)) begin
    if ($past(rd_req && !rd_ack)) assert (rd_req && rd_addr == $past(rd_addr));
    if ($past(wr_req && !wr_ack))
      assert (wr_req && wr_addr == $past(wr_addr) && wr_data == $past(wr_data) &&
              wr_strb == $past(wr_strb));
  end

  // D3 is in rv_dcache.sv (it needs the buffer count for the induction).

  // ------------------------------------------------------------------ cover
  reg [2:0] stores = 0;             // stores completed since reset, saturating
  always @(posedge clk) if (done && pwe && stores != 7) stores <= stores + 1;
  always @* if (rst_n) cover (stores >= 4 && wr_req && pend && pwe && stall);   // buffer full
endmodule
