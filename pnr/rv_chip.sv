// rv_chip.sv - the top level for physical design.
//
// rv_top with the configuration that goes through place and route (512-byte
// instruction and data caches, branch predictor on) and only the pins a chip
// needs: clock, reset and the AXI4-Lite master port. The RVFI retire port is
// a verification interface, left unconnected here, so synthesis removes its
// logic. Simulation keeps using rv_top (tb/tb_top.sv), where 2 KB caches are
// the default and 512 bytes is one of the verified sizes.

module rv_chip (
  input  logic        clk,
  input  logic        rst_n,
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
  input  logic [1:0]  m_rresp
);

  rv_top #(
    .RESET_PC     (32'h8000_0000),
    .BPRED        (1'b1),
    .ICACHE_BYTES (512),
    .DCACHE_BYTES (512)
  ) u_top (
    .clk (clk), .rst_n (rst_n),
    .m_awvalid (m_awvalid), .m_awready (m_awready), .m_awaddr (m_awaddr), .m_awprot (m_awprot),
    .m_wvalid  (m_wvalid),  .m_wready  (m_wready),  .m_wdata  (m_wdata),  .m_wstrb  (m_wstrb),
    .m_bvalid  (m_bvalid),  .m_bready  (m_bready),  .m_bresp  (m_bresp),
    .m_arvalid (m_arvalid), .m_arready (m_arready), .m_araddr (m_araddr), .m_arprot (m_arprot),
    .m_rvalid  (m_rvalid),  .m_rready  (m_rready),  .m_rdata  (m_rdata),  .m_rresp  (m_rresp),
    .rvfi_valid (), .rvfi_order (), .rvfi_insn (), .rvfi_trap (), .rvfi_halt (), .rvfi_intr (),
    .rvfi_mode (), .rvfi_ixl (), .rvfi_rs1_addr (), .rvfi_rs2_addr (), .rvfi_rs1_rdata (),
    .rvfi_rs2_rdata (), .rvfi_rd_addr (), .rvfi_rd_wdata (), .rvfi_pc_rdata (), .rvfi_pc_wdata (),
    .rvfi_mem_addr (), .rvfi_mem_rmask (), .rvfi_mem_wmask (), .rvfi_mem_rdata (), .rvfi_mem_wdata ()
  );

endmodule
