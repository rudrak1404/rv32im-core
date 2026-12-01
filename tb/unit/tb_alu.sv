// tb_alu.sv - self-checking test of rv_alu and rv_branch.
//
// Reference model: written independently below with 64-bit arithmetic.
// Stimulus: every shift amount for the shifts, every pair of corner values for
// every operation, and 200,000 random operand pairs.

`timescale 1ns/1ps

module tb_alu;
  import rv_pkg::*;

  alu_op_e     op;
  br_op_e      bop;
  logic [31:0] a, b, y;
  logic        taken;
  longint      checks = 0;

  rv_alu    u_alu    (.op(op),  .a(a), .b(b), .y(y));
  rv_branch u_branch (.op(bop), .a(a), .b(b), .taken(taken));

  function automatic logic [31:0] ref_alu(alu_op_e o, logic [31:0] x, logic [31:0] z);
    longint sx, sz;
    sx = longint'($signed(x));
    sz = longint'($signed(z));
    case (o)
      ALU_ADD:    return 32'(x + z);
      ALU_SUB:    return 32'(x - z);
      ALU_SLL:    return 32'(longint'(x) << z[4:0]);
      ALU_SLT:    return (sx < sz) ? 32'd1 : 32'd0;
      ALU_SLTU:   return ({32'd0, x} < {32'd0, z}) ? 32'd1 : 32'd0;
      ALU_XOR:    return x ^ z;
      ALU_SRL:    return 32'({32'd0, x} >> z[4:0]);
      ALU_SRA:    return 32'(sx >>> z[4:0]);
      ALU_OR:     return x | z;
      ALU_AND:    return x & z;
      ALU_PASS_B: return z;
      default:    return 32'hx;
    endcase
  endfunction

  function automatic logic ref_br(br_op_e o, logic [31:0] x, logic [31:0] z);
    longint sx, sz, ux, uz;
    sx = longint'($signed(x));  sz = longint'($signed(z));
    ux = longint'({32'd0, x});  uz = longint'({32'd0, z});
    case (o)
      BR_BEQ:  return x == z;
      BR_BNE:  return x != z;
      BR_BLT:  return sx < sz;
      BR_BGE:  return sx >= sz;
      BR_BLTU: return ux < uz;
      BR_BGEU: return ux >= uz;
      default: return 1'b0;
    endcase
  endfunction

  task automatic check(alu_op_e o, br_op_e bo, logic [31:0] x, logic [31:0] z);
    op = o; bop = bo; a = x; b = z;
    #1;
    if (y !== ref_alu(o, x, z)) begin
      $display("ALU MISMATCH op=%s a=%h b=%h got=%h exp=%h", o.name(), x, z, y, ref_alu(o, x, z));
      $fatal(1);
    end
    if (taken !== ref_br(bo, x, z)) begin
      $display("BRANCH MISMATCH op=%s a=%h b=%h got=%b", bo.name(), x, z, taken);
      $fatal(1);
    end
    checks++;
  endtask

  localparam int NC = 9;
  logic [31:0] corners [NC] = '{32'h0, 32'h1, 32'hFFFF_FFFF, 32'h8000_0000,
                                32'h7FFF_FFFF, 32'h8000_0001, 32'h0000_001F,
                                32'h0000_0020, 32'hAAAA_5555};

  initial begin
    void'($urandom(32'h1234_5678));

    // Every shift amount, including the bits above [4:0] that must be ignored.
    for (int s = 0; s < 64; s++) begin
      for (int r = 0; r < 16; r++) begin
        logic [31:0] x;
        x = $urandom();
        check(ALU_SLL, BR_NONE, x, 32'(s));
        check(ALU_SRL, BR_NONE, x, 32'(s));
        check(ALU_SRA, BR_NONE, x, 32'(s));
        check(ALU_SRA, BR_NONE, x | 32'h8000_0000, 32'(s) | 32'hFFFF_FFC0);
      end
    end

    // Every operation on every pair of corner values.
    for (int o = 0; o <= int'(ALU_PASS_B); o++)
      for (int i = 0; i < NC; i++)
        for (int j = 0; j < NC; j++)
          check(alu_op_e'(o), br_op_e'(o % 7), corners[i], corners[j]);

    // Random operands.
    for (int n = 0; n < 200000; n++) begin
      logic [31:0] x, z;
      x = $urandom();
      z = (n % 4 == 0) ? x : $urandom();           // equal operands for branches
      check(alu_op_e'(n % (int'(ALU_PASS_B) + 1)), br_op_e'(n % 7), x, z);
    end

    $display("UNIT PASS tb_alu checks=%0d", checks);
    $finish;
  end

endmodule
