// rv_load_align.sv - pick the addressed bytes out of the word memory returns
// during MEM and sign- or zero-extend them.

module rv_load_align
  import rv_pkg::*;
(
  input  logic [1:0]  offset,
  input  mem_size_e   size,
  input  logic        is_unsigned,
  input  logic [31:0] rdata,
  output logic [31:0] load_data
);

  logic [31:0] shifted;
  assign shifted = rdata >> {offset, 3'b000};

  always_comb begin
    unique case (size)
      MEM_B:   load_data = is_unsigned ? {24'b0, shifted[7:0]}
                                       : {{24{shifted[7]}}, shifted[7:0]};
      MEM_H:   load_data = is_unsigned ? {16'b0, shifted[15:0]}
                                       : {{16{shifted[15]}}, shifted[15:0]};
      default: load_data = shifted;
    endcase
  end

endmodule
