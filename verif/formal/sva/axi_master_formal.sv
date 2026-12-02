// axi_master_formal.sv - formal harness for rv_axi_master (make sva).
//
// Every input of the master is free in every cycle: the cache-side requests
// with their addresses and data, and the slave's ready, valid and response
// signals. The slave is assumed to keep the AXI rules that bind a slave (a
// response only for a request it accepted). Under that, the proof shows that
// the master keeps the rules that bind a master, for every input sequence:
//
//   P1  ARVALID, AWVALID, WVALID stay high until their READY, with the
//       address, protection, data and strobes unchanged meanwhile
//   P2  no VALID while reset is asserted
//   P3  at most one read and one write outstanding; no new address while
//       one is
//   P4  ordering: a read address goes out only when no write is in flight
//       and the write buffer is empty, so every read sees every older store
//   P5  each read response goes back to exactly one cache port, the one that
//       asked, with the bus data; a write is acknowledged only by its B beat
//   P6  progress: with a slave that never stalls a channel for more than 3
//       cycles, a write completes, and a started read returns, within a
//       bounded number of cycles
//
// The properties are clocked immediate assertions ($past), the SVA subset
// that open-source Yosys reads.

module axi_master_formal (
  input clk
);
  // Reset in the first cycle only.
  wire rst_n = !$initstate;

  (* anyseq *) wire        ic_req, dc_req, wr_req;
  (* anyseq *) wire [31:0] ic_addr, dc_addr, wr_addr, wr_data;
  (* anyseq *) wire [3:0]  wr_strb;
  (* anyseq *) wire        m_awready, m_wready, m_bvalid, m_arready, m_rvalid;
  (* anyseq *) wire [1:0]  m_bresp, m_rresp;
  (* anyseq *) wire [31:0] m_rdata;

  wire        ic_ack, dc_ack, wr_ack;
  wire [31:0] rd_data;
  wire        m_awvalid, m_wvalid, m_bready, m_arvalid, m_rready;
  wire [31:0] m_awaddr, m_wdata, m_araddr;
  wire [3:0]  m_wstrb;
  wire [2:0]  m_awprot, m_arprot;

  rv_axi_master dut (
    .clk (clk), .rst_n (rst_n),
    .ic_req (ic_req), .ic_addr (ic_addr), .ic_ack (ic_ack),
    .dc_req (dc_req), .dc_addr (dc_addr), .dc_ack (dc_ack),
    .rd_data (rd_data),
    .wr_req (wr_req), .wr_addr (wr_addr), .wr_data (wr_data), .wr_strb (wr_strb),
    .wr_ack (wr_ack),
    .m_awvalid (m_awvalid), .m_awready (m_awready), .m_awaddr (m_awaddr), .m_awprot (m_awprot),
    .m_wvalid (m_wvalid), .m_wready (m_wready), .m_wdata (m_wdata), .m_wstrb (m_wstrb),
    .m_bvalid (m_bvalid), .m_bready (m_bready), .m_bresp (m_bresp),
    .m_arvalid (m_arvalid), .m_arready (m_arready), .m_araddr (m_araddr), .m_arprot (m_arprot),
    .m_rvalid (m_rvalid), .m_rready (m_rready), .m_rdata (m_rdata), .m_rresp (m_rresp)
  );

  // ------------------------------------------------------------------ bus
  // Transfers outstanding, counted from the handshakes alone.
  wire ar_hs = m_arvalid && m_arready;
  wire r_hs  = m_rvalid  && m_rready;
  wire aw_hs = m_awvalid && m_awready;
  wire w_hs  = m_wvalid  && m_wready;
  wire b_hs  = m_bvalid  && m_bready;

  reg [1:0] rd_out = 0, aw_out = 0, w_out = 0;   // accepted, response pending
  reg       rd_for_d = 0;                        // the read in flight is the D-cache's
  reg       rd_req_d = 0;                        // a D-cache read was asked when AR went out
  always @(posedge clk) begin
    if (!rst_n) begin
      rd_out <= 0; aw_out <= 0; w_out <= 0;
    end else begin
      rd_out <= rd_out + ar_hs - r_hs;
      aw_out <= aw_out + aw_hs - b_hs;
      w_out  <= w_out  + w_hs  - b_hs;
    end
  end

  // Which port the read belongs to: decided when ARVALID rises.
  always @(posedge clk)
    if (m_arvalid && !$past(m_arvalid) && rst_n) rd_for_d <= (m_arprot == 3'b001);

  // ------------------------------------------------------------------ slave
  // A slave answers only what it accepted (and holds its answer until taken).
  always @* begin
    if (rd_out == 0) assume (!m_rvalid);
    if (aw_out == 0 || w_out == 0) assume (!m_bvalid);
  end
  always @(posedge clk) if (rst_n && $past(rst_n)) begin
    if ($past(m_rvalid && !m_rready)) assume (m_rvalid && m_rdata == $past(m_rdata));
    if ($past(m_bvalid && !m_bready)) assume (m_bvalid);
  end

  // ------------------------------------------------------------------ P1, P2
  always @(posedge clk) if (rst_n && $past(rst_n)) begin
    if ($past(m_arvalid && !m_arready))
      assert (m_arvalid && m_araddr == $past(m_araddr) && m_arprot == $past(m_arprot));
    if ($past(m_awvalid && !m_awready))
      assert (m_awvalid && m_awaddr == $past(m_awaddr) && m_awprot == $past(m_awprot));
    if ($past(m_wvalid && !m_wready))
      assert (m_wvalid && m_wdata == $past(m_wdata) && m_wstrb == $past(m_wstrb));
  end
  always @* if (!rst_n) assert (!m_arvalid && !m_awvalid && !m_wvalid);

  // ------------------------------------------------------------------ P3
  always @* if (rst_n) begin
    assert (rd_out <= 1 && aw_out <= 1 && w_out <= 1);
    if (rd_out != 0) assert (!m_arvalid);
    if (aw_out != 0) assert (!m_awvalid);
    if (w_out  != 0) assert (!m_wvalid);
  end

  // ------------------------------------------------------------------ P4
  // When ARVALID rises, the cycle before had no write in flight on the bus
  // and no store waiting in the write buffer.
  always @(posedge clk) if (rst_n && $past(rst_n))
    if (m_arvalid && !$past(m_arvalid))
      assert ($past(aw_out == 0 && w_out == 0 && !m_awvalid && !m_wvalid && !wr_req));

  // ------------------------------------------------------------------ P5
  always @* if (rst_n) begin
    assert (!(ic_ack && dc_ack));
    assert ((ic_ack || dc_ack) == r_hs);
    if (r_hs) assert (dc_ack == rd_for_d);
    if (ic_ack || dc_ack) assert (rd_data == m_rdata);
    assert (wr_ack == b_hs);
  end
  // A D-cache read goes out with data protection, an instruction fetch with
  // instruction protection; when both ask, the D-cache goes first.
  always @(posedge clk) if (rst_n && $past(rst_n))
    if (m_arvalid && !$past(m_arvalid)) begin
      assert (m_arprot == ($past(dc_req) ? 3'b001 : 3'b101));
      assert (m_araddr == ($past(dc_req) ? $past(dc_addr) : $past(ic_addr)));
      assert ($past(dc_req) || $past(ic_req));
    end
  // A write goes out with the buffer's address, data and strobes
  always @(posedge clk) if (rst_n && $past(rst_n))
    if (m_awvalid && !$past(m_awvalid))
      assert (m_awaddr == $past(wr_addr) && m_wdata == $past(wr_data) &&
              m_wstrb == $past(wr_strb) && m_wvalid && $past(wr_req));

  // ------------------------------------------------------------------ P6
`ifdef AXI_FAIR_SLAVE
  // The slave never holds back a channel the master waits on for more than
  // 3 cycles.
  reg [1:0] aw_wait = 0, w_wait = 0, b_wait = 0, ar_wait = 0, r_wait = 0;
  always @(posedge clk) begin
    aw_wait <= (m_awvalid && !m_awready) ? aw_wait + 1 : 0;
    w_wait  <= (m_wvalid  && !m_wready)  ? w_wait  + 1 : 0;
    b_wait  <= (m_bready  && !m_bvalid)  ? b_wait  + 1 : 0;
    ar_wait <= (m_arvalid && !m_arready) ? ar_wait + 1 : 0;
    r_wait  <= (m_rready  && !m_rvalid)  ? r_wait  + 1 : 0;
  end
  always @* begin
    if (aw_wait == 3) assume (m_awready);
    if (w_wait  == 3) assume (m_wready);
    if (b_wait  == 3) assume (m_bvalid);
    if (ar_wait == 3) assume (m_arready);
    if (r_wait  == 3) assume (m_rvalid);
  end

  // Cycles since a write left the buffer, and since a read address went out.
  reg [4:0] w_busy = 0, r_busy = 0;
  always @(posedge clk) begin
    w_busy <= (m_awvalid || m_wvalid || m_bready) ? w_busy + (w_busy != 31) : 0;
    r_busy <= (m_arvalid || m_rready) ? r_busy + (r_busy != 31) : 0;
  end
  always @* if (rst_n) begin
    assert (w_busy <= 8);    // AW and W at most 4 cycles, B at most 4 more
    assert (r_busy <= 8);    // AR at most 4 cycles, R at most 4 more
  end
`endif

  // ------------------------------------------------------------------ cover
  always @* if (rst_n) begin
    cover (ar_hs && aw_hs);                 // a read and a write start together
    cover (dc_ack);
    cover (ic_ack);
    cover (wr_ack && ic_req && dc_req);     // all three ports busy
  end
endmodule
