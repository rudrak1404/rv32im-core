// uvm_top.sv - rv_top for the pyuvm testbench (cocotb + Verilator).
//
// Clock, reset and the AXI4-Lite slave are driven from Python
// (verif/uvm/rv_uvm). The cov_ev output brings internal pipeline, predictor
// and cache events up to the top, so the coverage collector samples only
// top-level ports and Verilator needs no --public-flat-rw. Nothing here
// changes the design: it is rv_top plus wires.

module uvm_top #(
  parameter bit BPRED        = 1'b1,
  parameter int ICACHE_BYTES = 2048,
  parameter int DCACHE_BYTES = 2048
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
  output logic [31:0] rvfi_mem_wdata,
  // coverage events of this cycle, packed so that Python reads one signal
  // (bit numbers are EV_* in rv_uvm/monitors.py)
  output logic [22:0] cov_ev
);

  rv_top #(.RESET_PC(32'h8000_0000), .BPRED(BPRED),
           .ICACHE_BYTES(ICACHE_BYTES), .DCACHE_BYTES(DCACHE_BYTES)) dut (.*);

  assign cov_ev = {
    3'(dut.u_dcache.wb_count),                        // 22:20 write-buffer entries in use
    dut.u_dcache.st_block,                            // 19 store waits: write buffer full
    dut.u_dcache.st_go,                               // 18 store enters the write buffer
    dut.u_dcache.ld_unc,                              // 17 uncached load
    dut.u_dcache.ld_miss,                             // 16 D-cache load miss (refill)
    dut.u_dcache.ld_hit,                              // 15 D-cache load hit
    dut.ic_miss,                                      // 14 I-cache refill starts
    dut.u_core.bp_upd_pred_taken,                     // 13   ... it was predicted taken
    dut.u_core.bp_upd_taken,                          // 12   ... it was taken
    dut.u_core.bp_upd_is_br,                          // 11   ... it is a conditional branch
    dut.u_core.bp_upd_valid,                          // 10 predictor update (leaves EX)
    dut.u_core.e_valid && dut.u_core.w_fwd2,          //  9 EX rs2 forwarded from WB
    dut.u_core.e_valid && dut.u_core.w_fwd1,          //  8 EX rs1 forwarded from WB
    dut.u_core.e_valid && dut.u_core.m_fwd2,          //  7 EX rs2 forwarded from MEM
    dut.u_core.e_valid && dut.u_core.m_fwd1,          //  6 EX rs1 forwarded from MEM
    dut.fence_i,                                      //  5 FENCE.I leaves EX
    dut.u_core.redirect_m,                            //  4 trap entry or MRET (commit point)
    dut.u_core.redirect_e && dut.u_core.e_mispredict, //  3 EX redirect: wrong prediction
    dut.u_core.div_stall,                             //  2 EX holds an unfinished divide
    dut.u_core.load_use,                              //  1 ID waits for a late result
    dut.u_core.freeze                                 //  0 a memory is not ready
  };

endmodule
