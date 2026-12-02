#!/usr/bin/env python3
"""Generate the equivalence miters: this core against ultraembedded's riscv_core.

Adapted from riscv-equivalence-checking (formal/gen_templates.py, the
template miters between two RISC-V cores). A template is a short program
with symbolic constants, registers and opcodes, written as a Verilog
function word(k) of the instruction index. Both cores run the same program
from reset, each with its own one-cycle instruction memory and 8-word data
RAM, and each one's first full-word store to address 0 is captured. The miter
asserts that, after T cycles, both cores have stored and the two values are
equal: for every value of the symbolic inputs, within the BMC depth.

  A = ultraembedded riscv_core (third_party/ultraembedded_riscv, RV32IM)
  C = this core, rv_core (system memories replaced by the one-cycle ones)

With -DNEG the assertion becomes a_res + 1 == c_res, which must FAIL: it
shows the miter reaches the stores (no vacuous pass).

usage: gen_miters.py <out dir>   -> <out dir>/miter_<name>.v, and prints
                                    "name depth" lines for the runner
"""
import os
import sys

# Building a full 32-bit value in a register: lui + addi (the addi immediate
# is sign-extended, so the lui part is adjusted for it).
FULL_DECL = """
  (* anyconst *) wire [31:0] va;
  (* anyconst *) wire [31:0] vb;
"""
FULL_FUNCS = """
  function [31:0] lui_of(input [31:0] v, input [4:0] r);
    lui_of = {v[31:12] + {19'd0, v[11]}, r, 7'h37};
  endfunction
  function [31:0] addi_of(input [31:0] v, input [4:0] r);
    addi_of = {v[11:0], r, 3'b000, r, 7'h13};
  endfunction
"""

TEMPLATES = {
    # --- from riscv-equivalence-checking (unchanged programs) -------------
    # load/store path + load-use hazard
    "LU": dict(nw_max=9, decls="""
  (* anyconst *) wire [11:0] i1;
  (* anyconst *) wire [4:0]  ra;
  (* anyconst *) wire [4:0]  rb;
  (* anyconst *) wire [4:0]  rd;
  (* anyconst *) wire [2:0]  offw;   // word offset 1..7
  (* anyconst *) wire [1:0]  gap;    // nops between lw and its use (0 = load-use hazard)
""", assumes="""
  always @* assume (ra != 0 && rb != 0 && rd != 0 && offw != 0 && gap <= 2'd2);
""", word="""
  function [31:0] word(input [4:0] k);
    reg [11:0] off; reg [3:0] g;
    begin
      off = {7'd0, offw, 2'b00}; g = {2'b0, gap};
      if (k == 0) word = {i1, 5'd0, 3'b000, ra, 7'h13};                           // addi xa,x0,i1
      else if (k == 1) word = {off[11:5], ra, 5'd0, 3'b010, off[4:0], 7'h23};     // sw xa,off(x0)
      else if (k == 2) word = {off, 5'd0, 3'b010, rb, 7'h03};                     // lw xb,off(x0)
      else if (k < 3 + g) word = 32'h00000013;                                    // gap nops
      else if (k == 3 + g) word = {7'h00, rb, rb, 3'b000, rd, 7'h33};             // add xd,xb,xb
      else if (k == 4 + g) word = {7'd0, rd, 5'd0, 3'b010, 5'd0, 7'h23};          // sw xd,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # x0 stays zero, also right after a write to it
    "X0": dict(nw_max=8, decls="""
  (* anyconst *) wire [11:0] i1;
  (* anyconst *) wire [4:0]  rd;
  (* anyconst *) wire [1:0]  gap;
""", assumes="""
  always @* assume (rd != 0 && gap <= 2'd2);
""", word="""
  function [31:0] word(input [4:0] k);
    reg [3:0] g;
    begin
      g = {2'b0, gap};
      if (k == 0) word = {i1, 5'd0, 3'b000, 5'd0, 7'h13};                         // addi x0,x0,i1
      else if (k < 1 + g) word = 32'h00000013;
      else if (k == 1 + g) word = {7'h00, 5'd0, 5'd0, 3'b000, rd, 7'h33};         // add xd,x0,x0
      else if (k == 2 + g) word = {7'd0, rd, 5'd0, 3'b010, 5'd0, 7'h23};          // sw xd,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # register file and forwarding with symbolic registers (ra may equal rb)
    "RF": dict(nw_max=9, decls="""
  (* anyconst *) wire [11:0] i1;
  (* anyconst *) wire [11:0] i2;
  (* anyconst *) wire [4:0]  ra;
  (* anyconst *) wire [4:0]  rb;
  (* anyconst *) wire [4:0]  rd;
  (* anyconst *) wire [2:0]  offw;
  (* anyconst *) wire [2:0]  gap;
""", assumes="""
  always @* assume (ra != 0 && rb != 0 && rd != 0 && offw != 0 && gap <= 3'd4);
""", word="""
  function [31:0] word(input [4:0] k);
    reg [11:0] off; reg [3:0] g;
    begin
      off = {7'd0, offw, 2'b00}; g = {1'b0, gap};
      if (k == 0) word = {i1, 5'd0, 3'b000, ra, 7'h13};                           // addi xa,x0,i1
      else if (k == 1) word = {i2, 5'd0, 3'b000, rb, 7'h13};                      // addi xb,x0,i2
      else if (k == 2) word = {off[11:5], rb, 5'd0, 3'b010, off[4:0], 7'h23};     // sw xb,off(x0)
      else if (k < 3 + g) word = 32'h00000013;
      else if (k == 3 + g) word = {7'h00, rb, ra, 3'b000, rd, 7'h33};             // add xd,xa,xb
      else if (k == 4 + g) word = {7'd0, rd, 5'd0, 3'b010, 5'd0, 7'h23};          // sw xd,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # --- new for this core -------------------------------------------------
    # every R-type ALU op on full 32-bit operands, with forwarding gap
    "ALU_R": dict(nw_max=9, decls=FULL_DECL + """
  (* anyconst *) wire [3:0]  opsel;
  (* anyconst *) wire [1:0]  gap;
""", assumes="""
  always @* assume (opsel <= 4'd9 && gap <= 2'd2);
""", word=FULL_FUNCS + """
  function [31:0] word(input [4:0] k);
    reg [6:0] f7; reg [2:0] f3; reg [3:0] g;
    begin
      g = {2'b0, gap};
      case (opsel)
        4'd0: begin f7 = 7'h00; f3 = 3'd0; end   // ADD
        4'd1: begin f7 = 7'h20; f3 = 3'd0; end   // SUB
        4'd2: begin f7 = 7'h00; f3 = 3'd1; end   // SLL
        4'd3: begin f7 = 7'h00; f3 = 3'd2; end   // SLT
        4'd4: begin f7 = 7'h00; f3 = 3'd3; end   // SLTU
        4'd5: begin f7 = 7'h00; f3 = 3'd4; end   // XOR
        4'd6: begin f7 = 7'h00; f3 = 3'd5; end   // SRL
        4'd7: begin f7 = 7'h20; f3 = 3'd5; end   // SRA
        4'd8: begin f7 = 7'h00; f3 = 3'd6; end   // OR
        default: begin f7 = 7'h00; f3 = 3'd7; end // AND
      endcase
      if (k == 0) word = lui_of(va, 5'd1);
      else if (k == 1) word = addi_of(va, 5'd1);
      else if (k == 2) word = lui_of(vb, 5'd2);
      else if (k == 3) word = addi_of(vb, 5'd2);
      else if (k < 4 + g) word = 32'h00000013;
      else if (k == 4 + g) word = {f7, 5'd2, 5'd1, f3, 5'd3, 7'h33};              // OP x3,x1,x2
      else if (k == 5 + g) word = {7'd0, 5'd3, 5'd0, 3'b010, 5'd0, 7'h23};        // sw x3,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # every I-type ALU op (shifts included) on a full 32-bit operand
    "ALU_I": dict(nw_max=7, decls=FULL_DECL + """
  (* anyconst *) wire [3:0]  opsel;
  (* anyconst *) wire [11:0] imm;
""", assumes="""
  always @* assume (opsel <= 4'd8);
""", word=FULL_FUNCS + """
  function [31:0] word(input [4:0] k);
    reg [31:0] w;
    begin
      case (opsel)
        4'd0: w = {imm, 5'd1, 3'd0, 5'd3, 7'h13};                 // ADDI
        4'd1: w = {imm, 5'd1, 3'd2, 5'd3, 7'h13};                 // SLTI
        4'd2: w = {imm, 5'd1, 3'd3, 5'd3, 7'h13};                 // SLTIU
        4'd3: w = {imm, 5'd1, 3'd4, 5'd3, 7'h13};                 // XORI
        4'd4: w = {imm, 5'd1, 3'd6, 5'd3, 7'h13};                 // ORI
        4'd5: w = {imm, 5'd1, 3'd7, 5'd3, 7'h13};                 // ANDI
        4'd6: w = {7'h00, imm[4:0], 5'd1, 3'd1, 5'd3, 7'h13};    // SLLI
        4'd7: w = {7'h00, imm[4:0], 5'd1, 3'd5, 5'd3, 7'h13};    // SRLI
        default: w = {7'h20, imm[4:0], 5'd1, 3'd5, 5'd3, 7'h13}; // SRAI
      endcase
      if (k == 0) word = lui_of(va, 5'd1);
      else if (k == 1) word = addi_of(va, 5'd1);
      else if (k == 2) word = w;                                                  // OPI x3,x1,imm
      else if (k == 3) word = {7'd0, 5'd3, 5'd0, 3'b010, 5'd0, 7'h23};            // sw x3,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # every branch, taken and not taken, forward, with forwarding into it:
    # x7 = 15 on the fall-through path, 8 when taken (the taken path skips x5)
    "BR": dict(nw_max=13, decls=FULL_DECL + """
  (* anyconst *) wire [2:0]  bsel;
  (* anyconst *) wire [1:0]  gap;
""", assumes="""
  always @* assume (bsel != 3'd2 && bsel != 3'd3 && gap <= 2'd2);
""", word=FULL_FUNCS + """
  function [31:0] word(input [4:0] k);
    reg [3:0] g;
    begin
      g = {2'b0, gap};
      if (k == 0) word = lui_of(va, 5'd1);
      else if (k == 1) word = addi_of(va, 5'd1);
      else if (k == 2) word = lui_of(vb, 5'd2);
      else if (k == 3) word = addi_of(vb, 5'd2);
      else if (k < 4 + g) word = 32'h00000013;
      else if (k == 4 + g) word = {7'd0, 5'd2, 5'd1, bsel, 5'b01000, 7'h63};    // B<op> x1,x2,+8
      else if (k == 5 + g) word = 32'h00700293;                                   // addi x5,x0,7
      else if (k == 6 + g) word = 32'h00800313;                                   // addi x6,x0,8
      else if (k == 7 + g) word = 32'h006283B3;                                   // add x7,x5,x6
      else if (k == 8 + g) word = 32'h00702023;                                   // sw x7,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # stores of every size and offset, then loads of every size, offset and
    # sign: x1 = va; sw x1,4; S<ssel> x2(vb),soff; L<lsel> x3,loff; sw x3,0
    "LS": dict(nw_max=10, decls=FULL_DECL + """
  (* anyconst *) wire [1:0]  ssel;   // sb, sh, sw
  (* anyconst *) wire [2:0]  lsel;   // lb, lh, lw, lbu, lhu
  (* anyconst *) wire [1:0]  soff;
  (* anyconst *) wire [1:0]  loff;
""", assumes="""
  always @* assume (ssel <= 2'd2 && (lsel <= 3'd2 || lsel == 3'd4 || lsel == 3'd5));
  always @* assume ((ssel == 2'd0) || (ssel == 2'd1 && !soff[0]) || (ssel == 2'd2 && soff == 0));
  always @* assume ((lsel[1:0] == 2'd0) || (lsel[1:0] == 2'd1 && !loff[0]) || (lsel == 3'd2 && loff == 0));
""", word=FULL_FUNCS + """
  function [31:0] word(input [4:0] k);
    reg [11:0] so, lo;
    begin
      so = {9'd0, 1'b1, soff}; lo = {9'd0, 1'b1, loff};                          // byte 4 + offset
      if (k == 0) word = lui_of(va, 5'd1);
      else if (k == 1) word = addi_of(va, 5'd1);
      else if (k == 2) word = lui_of(vb, 5'd2);
      else if (k == 3) word = addi_of(vb, 5'd2);
      else if (k == 4) word = {7'd0, 5'd1, 5'd0, 3'b010, 5'd4, 7'h23};            // sw x1,4(x0)
      else if (k == 5) word = {so[11:5], 5'd2, 5'd0, 1'b0, ssel, so[4:0], 7'h23}; // S<size> x2,so(x0)
      else if (k == 6) word = {lo, 5'd0, lsel, 5'd3, 7'h03};                      // L<size> x3,lo(x0)
      else if (k == 7) word = {7'd0, 5'd3, 5'd0, 3'b010, 5'd0, 7'h23};            // sw x3,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # JAL and JALR: link values, and a JALR through a register just written
    # (program and targets in the comment of JMP_WORD below)
    "JMP": dict(nw_max=12, decls="""
  (* anyconst *) wire [1:0]  gap;
""", assumes="""
  always @* assume (gap <= 2'd2);
""", word=None),
    # multiply and divide, small operands ([-8, 7]: tractable for the
    # multipliers), with forwarding gap
    "MD": dict(nw_max=8, extra_cycles=80, decls="""
  (* anyconst *) wire [11:0] i1;
  (* anyconst *) wire [11:0] i2;
  (* anyconst *) wire [2:0]  opsel;  // mul, mulh, mulhsu, mulhu, div, divu, rem, remu
  (* anyconst *) wire [1:0]  gap;
""", assumes="""
  always @* assume ((i1[11:3] == 9'h000 || i1[11:3] == 9'h1FF) && (i2[11:3] == 9'h000 || i2[11:3] == 9'h1FF));
  always @* assume (gap <= 2'd2);
""", word="""
  function [31:0] word(input [4:0] k);
    reg [3:0] g;
    begin
      g = {2'b0, gap};
      if (k == 0) word = {i1, 5'd0, 3'b000, 5'd1, 7'h13};                         // addi x1,x0,i1
      else if (k == 1) word = {i2, 5'd0, 3'b000, 5'd2, 7'h13};                    // addi x2,x0,i2
      else if (k < 2 + g) word = 32'h00000013;
      else if (k == 2 + g) word = {7'h01, 5'd2, 5'd1, opsel, 5'd3, 7'h33};        // M-op x3,x1,x2
      else if (k == 3 + g) word = {7'd0, 5'd3, 5'd0, 3'b010, 5'd0, 7'h23};        // sw x3,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
    # multiply and divide on corner operands: 0, 1, -1, 2, INT_MIN, INT_MAX,
    # 0x55555555 for each side (x/0, INT_MIN/-1, sign handling of MULH*)
    "MD_CORNER": dict(nw_max=8, extra_cycles=80, decls="""
  (* anyconst *) wire [2:0]  sa;
  (* anyconst *) wire [2:0]  sb;
  (* anyconst *) wire [2:0]  opsel;
""", assumes="""
  always @* assume (sa != 3'd7 && sb != 3'd7);
""", word=FULL_FUNCS + """
  function [31:0] corner(input [2:0] s);
    case (s)
      3'd0: corner = 32'h00000000;
      3'd1: corner = 32'h00000001;
      3'd2: corner = 32'hFFFFFFFF;
      3'd3: corner = 32'h00000002;
      3'd4: corner = 32'h80000000;
      3'd5: corner = 32'h7FFFFFFF;
      default: corner = 32'h55555555;
    endcase
  endfunction
  function [31:0] word(input [4:0] k);
    begin
      if (k == 0) word = lui_of(corner(sa), 5'd1);
      else if (k == 1) word = addi_of(corner(sa), 5'd1);
      else if (k == 2) word = lui_of(corner(sb), 5'd2);
      else if (k == 3) word = addi_of(corner(sb), 5'd2);
      else if (k == 4) word = {7'h01, 5'd2, 5'd1, opsel, 5'd3, 7'h33};            // M-op x3,x1,x2
      else if (k == 5) word = {7'd0, 5'd3, 5'd0, 3'b010, 5'd0, 7'h23};            // sw x3,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""),
}

# JMP, written out (the program depends on gap, so the targets move with it):
#   k0      addi x1,x0,T      T = byte address of the jalr target (k = 6 + g)
#   k1..    g nops            (forwarding distance from x1 to the jalr)
#   k1+g    jal  x2,+8        skips the next word; x2 = pc + 4
#   k2+g    addi x5,x0,1      skipped
#   k3+g    jalr x3,0(x1)     to k6+g; x3 = pc + 4
#   k4+g    addi x5,x0,2      skipped
#   k5+g    addi x5,x0,3      skipped
#   k6+g    add  x4,x2,x3
#   k7+g    sw   x4,0(x0)
TEMPLATES["JMP"]["word"] = JMP_WORD = """
  function [31:0] word(input [4:0] k);
    reg [3:0] g; reg [11:0] t;
    begin
      g = {2'b0, gap}; t = {5'd0, 5'd6 + {3'd0, gap}, 2'b00};
      if (k == 0) word = {t, 5'd0, 3'b000, 5'd1, 7'h13};                          // addi x1,x0,t
      else if (k < 1 + g) word = 32'h00000013;
      else if (k == 1 + g) word = 32'h0080016F;                                   // jal x2,+8
      else if (k == 2 + g) word = 32'h00100293;                                   // addi x5,x0,1
      else if (k == 3 + g) word = 32'h000081E7;                                   // jalr x3,0(x1)
      else if (k == 4 + g) word = 32'h00200293;                                   // addi x5,x0,2
      else if (k == 5 + g) word = 32'h00300293;                                   // addi x5,x0,3
      else if (k == 6 + g) word = 32'h00310233;                                   // add x4,x2,x3
      else if (k == 7 + g) word = 32'h00402023;                                   // sw x4,0(x0)
      else word = 32'h00000013;
    end
  endfunction
"""

A_BODY = r"""
  // ---- A: ultraembedded riscv_core (as in riscv-equivalence-checking)
  wire a_rst = (cnt < 2);
  wire [31:0] a_i_pc, a_d_addr, a_d_wdata; wire a_i_rd, a_d_rd; wire [3:0] a_d_wr; wire [10:0] a_d_tag;
  reg a_i_valid = 0; reg [31:0] a_i_inst = 0; reg a_d_ack = 0; reg [10:0] a_d_rtag = 0; reg [31:0] a_d_rdata = 0;
  reg [255:0] a_dm = 0;
  wire [2:0] a_dw = a_d_addr[4:2];
  riscv_core #(.SUPPORT_MULDIV(1), .SUPPORT_SUPER(0), .SUPPORT_MMU(0)) dut_a(
    .clk_i(clk), .rst_i(a_rst),
    .mem_d_data_rd_i(a_d_rdata), .mem_d_accept_i(1'b1), .mem_d_ack_i(a_d_ack), .mem_d_error_i(1'b0), .mem_d_resp_tag_i(a_d_rtag),
    .mem_i_accept_i(1'b1), .mem_i_valid_i(a_i_valid), .mem_i_error_i(1'b0), .mem_i_inst_i(a_i_inst),
    .intr_i(1'b0), .reset_vector_i(32'h0), .cpu_id_i(32'h0),
    .mem_d_addr_o(a_d_addr), .mem_d_data_wr_o(a_d_wdata), .mem_d_rd_o(a_d_rd), .mem_d_wr_o(a_d_wr),
    .mem_d_cacheable_o(), .mem_d_req_tag_o(a_d_tag), .mem_d_invalidate_o(), .mem_d_writeback_o(), .mem_d_flush_o(),
    .mem_i_rd_o(a_i_rd), .mem_i_flush_o(), .mem_i_invalidate_o(), .mem_i_pc_o(a_i_pc));
  reg a_got = 0; reg [31:0] a_res = 0;
  always @(posedge clk) begin
    a_i_valid <= a_i_rd; a_i_inst <= (a_i_pc[31:7] == 0) ? word(a_i_pc[6:2]) : 32'h00000013;
    a_d_ack <= (a_d_rd || a_d_wr != 0); a_d_rtag <= a_d_tag;
    if (a_d_rd) a_d_rdata <= a_dm[32*a_dw +: 32];
    if (!a_rst && a_d_wr != 0) begin
      if (a_d_wr[0]) a_dm[32*a_dw +: 8]      <= a_d_wdata[7:0];
      if (a_d_wr[1]) a_dm[32*a_dw + 8 +: 8]  <= a_d_wdata[15:8];
      if (a_d_wr[2]) a_dm[32*a_dw + 16 +: 8] <= a_d_wdata[23:16];
      if (a_d_wr[3]) a_dm[32*a_dw + 24 +: 8] <= a_d_wdata[31:24];
      if (a_d_wr == 4'b1111 && a_d_addr == 32'd0 && !a_got) begin a_got <= 1; a_res <= a_d_wdata; end
    end
  end
"""

C_BODY = r"""
  // ---- C: this core, with one-cycle instruction and data memories (as tb_top's TCMs)
  wire c_rst_n = !(cnt < 2);
  wire [31:0] c_i_addr, c_d_addr, c_d_wdata; wire c_d_req, c_d_we; wire [3:0] c_d_be;
  reg [31:0] c_i_rdata = 0; reg [31:0] c_d_rdata = 0;
  reg [255:0] c_dm = 0;
  wire [2:0] c_dw = c_d_addr[4:2];
  rv_core #(.RESET_PC(32'h0), .BPRED(1'b1)) dut_c(
    .clk(clk), .rst_n(c_rst_n),
    .imem_addr(c_i_addr), .imem_rdata(c_i_rdata), .imem_wait(1'b0),
    .dmem_req(c_d_req), .dmem_we(c_d_we), .dmem_be(c_d_be), .dmem_addr(c_d_addr),
    .dmem_wdata(c_d_wdata), .dmem_rdata(c_d_rdata), .dmem_wait(1'b0),
    .fence_i(), .ev_icache_miss(1'b0), .ev_dcache_miss(1'b0));
  reg c_got = 0; reg [31:0] c_res = 0;
  always @(posedge clk) begin
    c_i_rdata <= (c_i_addr[31:7] == 0) ? word(c_i_addr[6:2]) : 32'h00000013;
    if (c_d_req && !c_d_we) c_d_rdata <= c_dm[32*c_dw +: 32];
    if (c_rst_n && c_d_req && c_d_we) begin
      if (c_d_be[0]) c_dm[32*c_dw +: 8]      <= c_d_wdata[7:0];
      if (c_d_be[1]) c_dm[32*c_dw + 8 +: 8]  <= c_d_wdata[15:8];
      if (c_d_be[2]) c_dm[32*c_dw + 16 +: 8] <= c_d_wdata[23:16];
      if (c_d_be[3]) c_dm[32*c_dw + 24 +: 8] <= c_d_wdata[31:24];
      if (c_d_be == 4'b1111 && c_d_addr == 32'd0 && !c_got) begin c_got <= 1; c_res <= c_d_wdata; end
    end
  end
"""


def emit(out, name, t):
    # budget: 3 cycles per word + 24 (riscv-equivalence-checking's A budget),
    # plus the divider's 32+ cycles for the M templates; too short a budget
    # fails (got stays 0), it cannot pass falsely
    T = 3 * t["nw_max"] + 24 + t.get("extra_cycles", 0)
    src = (f"// Generated by verif/equiv/gen_miters.py (template {name}), do not edit by hand.\n"
           f"module miter_{name}(input clk);\n" + t["decls"] + t["assumes"] + t["word"] +
           f"  localparam [7:0] T = 8'd{T};\n"
           "  reg [7:0] cnt = 0;\n"
           "  always @(posedge clk) cnt <= (cnt == 8'hFF) ? cnt : cnt + 1;\n" + A_BODY + C_BODY +
           "`ifdef NEG\n"
           "  always @* if (cnt == T) assert (a_got && c_got && a_res + 32'd1 == c_res);  // must FAIL\n"
           "`else\n"
           "  always @* if (cnt == T) assert (a_got && c_got && a_res == c_res);\n"
           "`endif\n"
           "endmodule\n")
    with open(os.path.join(out, f"miter_{name}.v"), "w", newline="\n") as f:
        f.write(src)
    return T + 2          # BMC frames: the assertion is checked in frame T


if __name__ == "__main__":
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, t in TEMPLATES.items():
        print(name, emit(out, name, t))
