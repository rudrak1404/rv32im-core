// tb_decoder.sv - exhaustive legality check of rv_decoder.
//
// For every opcode (all 128), every funct3 and every funct7, with random
// register fields, the decoder's `illegal` flag is compared with a reference
// legality function written from the RV32IM + Zicsr + Zifencei spec. Every
// legal instruction is also checked for basic control consistency.

`timescale 1ns/1ps

module tb_decoder;
  import rv_pkg::*;

  logic [31:0] instr;
  ctrl_t       ctrl;
  longint      checks = 0, legal_count = 0;

  rv_decoder dut (.instr(instr), .ctrl(ctrl));

  function automatic bit ref_legal(logic [31:0] i);
    logic [6:0] opc;
    logic [2:0] f3;
    logic [6:0] f7;
    opc = i[6:0];  f3 = i[14:12];  f7 = i[31:25];
    case (opc)
      7'b0110111, 7'b0010111, 7'b1101111: return 1;                 // LUI AUIPC JAL
      7'b1100111: return f3 == 3'd0;                                // JALR
      7'b1100011: return f3 != 3'd2 && f3 != 3'd3;                  // branches
      7'b0000011: return f3 inside {3'd0, 3'd1, 3'd2, 3'd4, 3'd5};  // loads
      7'b0100011: return f3 inside {3'd0, 3'd1, 3'd2};              // stores
      7'b0010011: begin                                             // OP-IMM
        if (f3 == 3'd1) return f7 == 7'h00;
        if (f3 == 3'd5) return f7 == 7'h00 || f7 == 7'h20;
        return 1;
      end
      7'b0110011: begin                                             // OP
        if (f7 == 7'h00 || f7 == 7'h01) return 1;
        if (f7 == 7'h20) return f3 == 3'd0 || f3 == 3'd5;
        return 0;
      end
      7'b0001111: return f3 == 3'd0 || f3 == 3'd1;                  // FENCE, FENCE.I
      7'b1110011: begin                                             // SYSTEM
        if (f3 == 3'd0)
          return i == 32'h0000_0073 || i == 32'h0010_0073 ||
                 i == 32'h3020_0073 || i == 32'h1050_0073;
        return f3 != 3'd4;   // CSR existence is checked later, in the CSR file
      end
      default: return 0;
    endcase
  endfunction

  task automatic check(logic [31:0] i);
    bit exp;
    instr = i;
    #1;
    exp = ref_legal(i);
    if (ctrl.illegal !== !exp) begin
      $display("LEGALITY MISMATCH instr=%h illegal=%b expected_legal=%b", i, ctrl.illegal, exp);
      $fatal(1);
    end
    if (ctrl.illegal) begin
      // An illegal instruction must not have side effects.
      if (ctrl.rd_we || ctrl.mem_read || ctrl.mem_write || ctrl.md_en ||
          ctrl.csr_wr || ctrl.jal || ctrl.jalr || ctrl.br_op != BR_NONE) begin
        $display("ILLEGAL WITH SIDE EFFECT instr=%h", i);
        $fatal(1);
      end
    end else begin
      legal_count++;
      if (ctrl.rd_we && ctrl.rd == 5'd0) begin
        $display("WRITE TO x0 ENABLED instr=%h", i);
        $fatal(1);
      end
      if (ctrl.mem_read && ctrl.mem_write) begin
        $display("LOAD AND STORE instr=%h", i);
        $fatal(1);
      end
    end
    checks++;
  endtask

  initial begin
    void'($urandom(32'h0dec_0de0));

    for (int opc = 0; opc < 128; opc++)
      for (int f3 = 0; f3 < 8; f3++)
        for (int f7 = 0; f7 < 128; f7++)
          for (int r = 0; r < 2; r++) begin
            logic [31:0] i;
            i = $urandom();
            i[6:0]   = 7'(opc);
            i[14:12] = 3'(f3);
            i[31:25] = 7'(f7);
            check(i);
          end

    // SYSTEM with funct3 = 0: the four legal encodings and near misses.
    check(32'h0000_0073);  check(32'h0010_0073);
    check(32'h3020_0073);  check(32'h1050_0073);
    check(32'h0000_00F3);  check(32'h0020_0073);
    check(32'h1020_0073);  check(32'h3020_8073);

    $display("UNIT PASS tb_decoder checks=%0d legal=%0d", checks, legal_count);
    $finish;
  end

endmodule
