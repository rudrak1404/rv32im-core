// rv_top.sv - the core with its memory system: instruction cache, data
// cache with write buffer, and one AXI4-Lite master port.
//
//   rv_core --imem--> rv_icache --\
//           --dmem--> rv_dcache ---+--> rv_axi_master --> AXI4-Lite
//
// rv_core on its own (with tightly coupled memories) is the configuration
// for formal verification; this is the system configuration.

module rv_top #(
  parameter logic [31:0] RESET_PC     = 32'h8000_0000,
  parameter bit          BPRED        = 1'b1,
  parameter int          ICACHE_BYTES = 2048,
  parameter int          DCACHE_BYTES = 2048,
  parameter int          WB_DEPTH     = 4
) (
  input  logic        clk,
  input  logic        rst_n,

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
  input  logic [1:0]  m_bresp,
  output logic        m_arvalid,
  input  logic        m_arready,
  output logic [31:0] m_araddr,
  output logic [2:0]  m_arprot,
  input  logic        m_rvalid,
  output logic        m_rready,
  input  logic [31:0] m_rdata,
  input  logic [1:0]  m_rresp,

  // RVFI retire trace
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

  logic [31:0] imem_addr, imem_rdata;
  logic        imem_wait, fence_i, ic_miss;
  logic        dmem_req, dmem_we, dmem_wait, dc_miss;
  logic [3:0]  dmem_be;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;

  logic        ic_req, ic_ack, dc_rd_req, dc_rd_ack;
  logic [31:0] ic_addr, dc_rd_addr, rd_data;
  logic        wr_req, wr_ack;
  logic [31:0] wr_addr, wr_data;
  logic [3:0]  wr_strb;

  rv_core #(.RESET_PC(RESET_PC), .BPRED(BPRED)) u_core (
    .clk            (clk),
    .rst_n          (rst_n),
    .imem_addr      (imem_addr),
    .imem_rdata     (imem_rdata),
    .imem_wait      (imem_wait),
    .dmem_req       (dmem_req),
    .dmem_we        (dmem_we),
    .dmem_be        (dmem_be),
    .dmem_addr      (dmem_addr),
    .dmem_wdata     (dmem_wdata),
    .dmem_rdata     (dmem_rdata),
    .dmem_wait      (dmem_wait),
    .fence_i        (fence_i),
    .ev_icache_miss (ic_miss),
    .ev_dcache_miss (dc_miss),
    .rvfi_valid     (rvfi_valid),
    .rvfi_order     (rvfi_order),
    .rvfi_insn      (rvfi_insn),
    .rvfi_trap      (rvfi_trap),
    .rvfi_halt      (rvfi_halt),
    .rvfi_intr      (rvfi_intr),
    .rvfi_mode      (rvfi_mode),
    .rvfi_ixl       (rvfi_ixl),
    .rvfi_rs1_addr  (rvfi_rs1_addr),
    .rvfi_rs2_addr  (rvfi_rs2_addr),
    .rvfi_rs1_rdata (rvfi_rs1_rdata),
    .rvfi_rs2_rdata (rvfi_rs2_rdata),
    .rvfi_rd_addr   (rvfi_rd_addr),
    .rvfi_rd_wdata  (rvfi_rd_wdata),
    .rvfi_pc_rdata  (rvfi_pc_rdata),
    .rvfi_pc_wdata  (rvfi_pc_wdata),
    .rvfi_mem_addr  (rvfi_mem_addr),
    .rvfi_mem_rmask (rvfi_mem_rmask),
    .rvfi_mem_wmask (rvfi_mem_wmask),
    .rvfi_mem_rdata (rvfi_mem_rdata),
    .rvfi_mem_wdata (rvfi_mem_wdata)
  );

  rv_icache #(.SIZE_BYTES(ICACHE_BYTES)) u_icache (
    .clk       (clk),
    .rst_n     (rst_n),
    .addr      (imem_addr),
    .rdata     (imem_rdata),
    .stall     (imem_wait),
    .flush     (fence_i),
    .miss      (ic_miss),
    .mem_req   (ic_req),
    .mem_addr  (ic_addr),
    .mem_ack   (ic_ack),
    .mem_rdata (rd_data)
  );

  rv_dcache #(.SIZE_BYTES(DCACHE_BYTES), .WB_DEPTH(WB_DEPTH)) u_dcache (
    .clk     (clk),
    .rst_n   (rst_n),
    .req     (dmem_req),
    .we      (dmem_we),
    .be      (dmem_be),
    .addr    (dmem_addr),
    .wdata   (dmem_wdata),
    .rdata   (dmem_rdata),
    .stall   (dmem_wait),
    .miss    (dc_miss),
    .rd_req  (dc_rd_req),
    .rd_addr (dc_rd_addr),
    .rd_ack  (dc_rd_ack),
    .rd_data (rd_data),
    .wr_req  (wr_req),
    .wr_addr (wr_addr),
    .wr_data (wr_data),
    .wr_strb (wr_strb),
    .wr_ack  (wr_ack)
  );

  rv_axi_master u_axi (
    .clk       (clk),
    .rst_n     (rst_n),
    .ic_req    (ic_req),
    .ic_addr   (ic_addr),
    .ic_ack    (ic_ack),
    .dc_req    (dc_rd_req),
    .dc_addr   (dc_rd_addr),
    .dc_ack    (dc_rd_ack),
    .rd_data   (rd_data),
    .wr_req    (wr_req),
    .wr_addr   (wr_addr),
    .wr_data   (wr_data),
    .wr_strb   (wr_strb),
    .wr_ack    (wr_ack),
    .m_awvalid (m_awvalid),
    .m_awready (m_awready),
    .m_awaddr  (m_awaddr),
    .m_awprot  (m_awprot),
    .m_wvalid  (m_wvalid),
    .m_wready  (m_wready),
    .m_wdata   (m_wdata),
    .m_wstrb   (m_wstrb),
    .m_bvalid  (m_bvalid),
    .m_bready  (m_bready),
    .m_bresp   (m_bresp),
    .m_arvalid (m_arvalid),
    .m_arready (m_arready),
    .m_araddr  (m_araddr),
    .m_arprot  (m_arprot),
    .m_rvalid  (m_rvalid),
    .m_rready  (m_rready),
    .m_rdata   (m_rdata),
    .m_rresp   (m_rresp)
  );

endmodule
