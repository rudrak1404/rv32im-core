// rv_regfile.sv - 31 x 32-bit register file, 2 read ports, 1 write port.
//
// x0 is not stored and always reads 0. A write in WB and a read in ID of the
// same register in the same cycle returns the new value (write-first bypass),
// so the pipeline needs no separate WB-to-ID forwarding path.

module rv_regfile (
  input  logic        clk,
  input  logic        rst_n,

  input  logic [4:0]  raddr1,
  output logic [31:0] rdata1,
  input  logic [4:0]  raddr2,
  output logic [31:0] rdata2,

  input  logic        we,
  input  logic [4:0]  waddr,
  input  logic [31:0] wdata
);

  logic [31:0] regs [1:31];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 1; i < 32; i++) regs[i] <= '0;
    end else if (we && waddr != 5'd0) begin
      regs[waddr] <= wdata;
    end
  end

  always_comb begin
    if (raddr1 == 5'd0)                  rdata1 = '0;
    else if (we && waddr == raddr1)      rdata1 = wdata;
    else                                 rdata1 = regs[raddr1];

    if (raddr2 == 5'd0)                  rdata2 = '0;
    else if (we && waddr == raddr2)      rdata2 = wdata;
    else                                 rdata2 = regs[raddr2];
  end

endmodule
