// rv_axi_master.sv - bus interface: the caches' word requests on one
// AXI4-Lite master port.
//
// Two read ports (instruction cache, data cache) and one write port (the
// data cache's write buffer). Every transfer is a single 32-bit beat, and at
// most one read and one write are outstanding at a time.
//
// Reads start only when the write side is idle and the write buffer is empty
// (wr_req low). This is the one ordering rule of the memory system: every
// read, whether a line refill, an uncached load or the I-cache refill after
// FENCE.I, sees every older store. When both caches want to read, the data
// cache goes first.
//
// The response codes (RRESP, BRESP) are not used: this core has no access
// fault exceptions, so a read of a hole returns whatever the slave sends.
//
// AxPROT: privileged, secure; ARPROT[2] marks instruction fetches.

module rv_axi_master (
  input  logic        clk,
  input  logic        rst_n,

  // Instruction cache read port
  input  logic        ic_req,
  input  logic [31:0] ic_addr,
  output logic        ic_ack,
  // Data cache read port
  input  logic        dc_req,
  input  logic [31:0] dc_addr,
  output logic        dc_ack,
  // Read data for either port, valid with its ack
  output logic [31:0] rd_data,

  // Data cache write port
  input  logic        wr_req,
  input  logic [31:0] wr_addr,
  input  logic [31:0] wr_data,
  input  logic [3:0]  wr_strb,
  output logic        wr_ack,

  // AXI4-Lite master
  output logic        m_awvalid,
  input  logic        m_awready,
  output logic [31:0] m_awaddr,
  output logic [2:0]  m_awprot,
  output logic        m_wvalid,
  input  logic        m_wready,
  output logic [31:0] m_wdata,
  output logic [3:0]  m_wstrb,
  input  logic        m_bvalid,
  output logic        m_bready,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [1:0]  m_bresp,
  /* verilator lint_on UNUSEDSIGNAL */
  output logic        m_arvalid,
  input  logic        m_arready,
  output logic [31:0] m_araddr,
  output logic [2:0]  m_arprot,
  input  logic        m_rvalid,
  output logic        m_rready,
  input  logic [31:0] m_rdata,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic [1:0]  m_rresp
  /* verilator lint_on UNUSEDSIGNAL */
);

  // ---------------------------------------------------------------- writes
  typedef enum logic [1:0] { W_IDLE, W_SEND, W_RESP } wstate_e;
  wstate_e     ws;
  logic        aw_pend, w_pend;     // address / data not yet accepted

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ws       <= W_IDLE;
      aw_pend  <= 1'b0;
      w_pend   <= 1'b0;
      m_awaddr <= '0;
      m_wdata  <= '0;
      m_wstrb  <= '0;
    end else begin
      unique case (ws)
        W_IDLE: if (wr_req) begin
          ws       <= W_SEND;
          aw_pend  <= 1'b1;
          w_pend   <= 1'b1;
          m_awaddr <= wr_addr;
          m_wdata  <= wr_data;
          m_wstrb  <= wr_strb;
        end
        W_SEND: begin
          if (m_awready) aw_pend <= 1'b0;
          if (m_wready)  w_pend  <= 1'b0;
          if ((!aw_pend || m_awready) && (!w_pend || m_wready)) ws <= W_RESP;
        end
        W_RESP: if (m_bvalid) ws <= W_IDLE;
        default: ws <= W_IDLE;
      endcase
    end
  end

  assign m_awvalid = (ws == W_SEND) && aw_pend;
  assign m_wvalid  = (ws == W_SEND) && w_pend;
  assign m_awprot  = 3'b001;
  assign m_bready  = (ws == W_RESP);
  assign wr_ack    = (ws == W_RESP) && m_bvalid;

  // ---------------------------------------------------------------- reads
  typedef enum logic [1:0] { R_IDLE, R_ADDR, R_DATA } rstate_e;
  rstate_e     rs;
  logic        r_dside;             // the read in flight belongs to the D-cache
  logic        reads_allowed;

  assign reads_allowed = (ws == W_IDLE) && !wr_req;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rs       <= R_IDLE;
      r_dside  <= 1'b0;
      m_araddr <= '0;
    end else begin
      unique case (rs)
        R_IDLE: if (reads_allowed && (dc_req || ic_req)) begin
          rs       <= R_ADDR;
          r_dside  <= dc_req;
          m_araddr <= dc_req ? dc_addr : ic_addr;
        end
        R_ADDR: if (m_arready) rs <= R_DATA;
        R_DATA: if (m_rvalid)  rs <= R_IDLE;
        default: rs <= R_IDLE;
      endcase
    end
  end

  assign m_arvalid = (rs == R_ADDR);
  assign m_arprot  = r_dside ? 3'b001 : 3'b101;
  assign m_rready  = (rs == R_DATA);
  assign ic_ack    = (rs == R_DATA) && m_rvalid && !r_dside;
  assign dc_ack    = (rs == R_DATA) && m_rvalid &&  r_dside;
  assign rd_data   = m_rdata;

endmodule
