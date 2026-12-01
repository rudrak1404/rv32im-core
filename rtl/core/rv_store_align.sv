// rv_store_align.sv - byte enables, lane-aligned store data and the
// misalignment check for a load/store request issued at the end of EX.

module rv_store_align
  import rv_pkg::*;
(
  input  logic [1:0]  addr,      // low address bits
  input  mem_size_e   size,
  input  logic [31:0] store_data,
  output logic [3:0]  be,
  output logic [31:0] wdata,
  output logic        misaligned
);

  always_comb begin
    unique case (size)
      MEM_B: begin
        be         = 4'b0001 << addr[1:0];
        wdata      = {4{store_data[7:0]}};
        misaligned = 1'b0;
      end
      MEM_H: begin
        be         = addr[1] ? 4'b1100 : 4'b0011;
        wdata      = {2{store_data[15:0]}};
        misaligned = addr[0];
      end
      default: begin
        be         = 4'b1111;
        wdata      = store_data;
        misaligned = (addr[1:0] != 2'b00);
      end
    endcase
  end

endmodule
