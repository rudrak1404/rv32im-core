// rv_decoder.sv - RV32IM + Zicsr instruction decoder (ID stage).
//
// Purely combinational. Every encoding that is not a legal RV32IM/Zicsr/M-mode
// instruction sets `illegal`; an illegal instruction never writes state.

module rv_decoder
  import rv_pkg::*;
(
  input  logic [31:0] instr,
  output ctrl_t       ctrl
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;
  logic [4:0] rd, rs1, rs2;

  assign opcode = instr[6:0];
  assign funct3 = instr[14:12];
  assign funct7 = instr[31:25];
  assign rd     = instr[11:7];
  assign rs1    = instr[19:15];
  assign rs2    = instr[24:20];

  // Immediates
  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
  assign imm_i = {{20{instr[31]}}, instr[31:20]};
  assign imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
  assign imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
  assign imm_u = {instr[31:12], 12'b0};
  assign imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

  always_comb begin
    ctrl              = '0;
    ctrl.rd           = rd;
    ctrl.rs1          = rs1;
    ctrl.rs2          = rs2;
    ctrl.alu_op       = ALU_ADD;
    ctrl.op_a_sel     = OPA_RS1;
    ctrl.op_b_sel     = OPB_IMM;
    ctrl.br_op        = BR_NONE;
    ctrl.mem_size     = mem_size_e'(funct3[1:0]);
    ctrl.mem_unsigned = funct3[2];
    ctrl.md_op        = md_op_e'(funct3);
    ctrl.csr_op       = CSR_NONE;
    ctrl.csr_addr     = instr[31:20];
    ctrl.wb_sel       = WB_ALU;

    unique case (opcode)
      OPC_LUI: begin
        ctrl.rd_we    = 1'b1;
        ctrl.imm      = imm_u;
        ctrl.alu_op   = ALU_PASS_B;
      end

      OPC_AUIPC: begin
        ctrl.rd_we    = 1'b1;
        ctrl.imm      = imm_u;
        ctrl.op_a_sel = OPA_PC;
      end

      OPC_JAL: begin
        ctrl.rd_we    = 1'b1;
        ctrl.imm      = imm_j;
        ctrl.jal      = 1'b1;
        ctrl.wb_sel   = WB_PC4;
      end

      OPC_JALR: begin
        ctrl.rd_we    = 1'b1;
        ctrl.use_rs1  = 1'b1;
        ctrl.imm      = imm_i;
        ctrl.jalr     = 1'b1;
        ctrl.wb_sel   = WB_PC4;
        ctrl.illegal  = (funct3 != 3'b000);
      end

      OPC_BRANCH: begin
        ctrl.use_rs1  = 1'b1;
        ctrl.use_rs2  = 1'b1;
        ctrl.imm      = imm_b;
        unique case (funct3)
          3'b000:  ctrl.br_op = BR_BEQ;
          3'b001:  ctrl.br_op = BR_BNE;
          3'b100:  ctrl.br_op = BR_BLT;
          3'b101:  ctrl.br_op = BR_BGE;
          3'b110:  ctrl.br_op = BR_BLTU;
          3'b111:  ctrl.br_op = BR_BGEU;
          default: ctrl.illegal = 1'b1;
        endcase
      end

      OPC_LOAD: begin
        ctrl.rd_we    = 1'b1;
        ctrl.use_rs1  = 1'b1;
        ctrl.imm      = imm_i;
        ctrl.mem_read = 1'b1;
        ctrl.wb_sel   = WB_MEM;
        // Legal: LB LH LW LBU LHU
        ctrl.illegal  = (funct3 == 3'b011) || (funct3 == 3'b110) || (funct3 == 3'b111);
      end

      OPC_STORE: begin
        ctrl.use_rs1   = 1'b1;
        ctrl.use_rs2   = 1'b1;
        ctrl.imm       = imm_s;
        ctrl.mem_write = 1'b1;
        ctrl.illegal   = (funct3[2] == 1'b1) || (funct3[1:0] == 2'b11);
      end

      OPC_OP_IMM: begin
        ctrl.rd_we    = 1'b1;
        ctrl.use_rs1  = 1'b1;
        ctrl.imm      = imm_i;
        unique case (funct3)
          3'b000: ctrl.alu_op = ALU_ADD;
          3'b010: ctrl.alu_op = ALU_SLT;
          3'b011: ctrl.alu_op = ALU_SLTU;
          3'b100: ctrl.alu_op = ALU_XOR;
          3'b110: ctrl.alu_op = ALU_OR;
          3'b111: ctrl.alu_op = ALU_AND;
          3'b001: begin
            ctrl.alu_op  = ALU_SLL;
            ctrl.illegal = (funct7 != 7'b0000000);  // shamt[5] must be 0 on RV32
          end
          3'b101: begin
            ctrl.alu_op  = funct7[5] ? ALU_SRA : ALU_SRL;
            ctrl.illegal = (funct7 != 7'b0000000) && (funct7 != 7'b0100000);
          end
          default: ;
        endcase
      end

      OPC_OP: begin
        ctrl.rd_we    = 1'b1;
        ctrl.use_rs1  = 1'b1;
        ctrl.use_rs2  = 1'b1;
        ctrl.op_b_sel = OPB_RS2;
        if (funct7 == 7'b0000001) begin
          ctrl.md_en  = 1'b1;
          ctrl.wb_sel = funct3[2] ? WB_DIV : WB_MUL;
        end else if (funct7 == 7'b0000000) begin
          unique case (funct3)
            3'b000: ctrl.alu_op = ALU_ADD;
            3'b001: ctrl.alu_op = ALU_SLL;
            3'b010: ctrl.alu_op = ALU_SLT;
            3'b011: ctrl.alu_op = ALU_SLTU;
            3'b100: ctrl.alu_op = ALU_XOR;
            3'b101: ctrl.alu_op = ALU_SRL;
            3'b110: ctrl.alu_op = ALU_OR;
            3'b111: ctrl.alu_op = ALU_AND;
          endcase
        end else if (funct7 == 7'b0100000) begin
          unique case (funct3)
            3'b000:  ctrl.alu_op = ALU_SUB;
            3'b101:  ctrl.alu_op = ALU_SRA;
            default: ctrl.illegal = 1'b1;
          endcase
        end else begin
          ctrl.illegal = 1'b1;
        end
      end

      OPC_MISC_MEM: begin
        // FENCE is a no-op for a single in-order hart with coherent memory.
        // FENCE.I flushes the instructions fetched after it.
        unique case (funct3)
          3'b000:  ;
          3'b001:  ctrl.fence_i = 1'b1;
          default: ctrl.illegal = 1'b1;
        endcase
      end

      OPC_SYSTEM: begin
        if (funct3 == 3'b000) begin
          unique case (instr)
            32'h0000_0073: ctrl.ecall  = 1'b1;
            32'h0010_0073: ctrl.ebreak = 1'b1;
            32'h3020_0073: ctrl.mret   = 1'b1;
            32'h1050_0073: ;                       // WFI: no interrupts, so a no-op
            default:       ctrl.illegal = 1'b1;
          endcase
        end else if (funct3 == 3'b100) begin
          ctrl.illegal = 1'b1;
        end else begin
          ctrl.csr_op  = csr_op_e'(funct3[1:0]);
          ctrl.csr_imm = funct3[2];
          ctrl.use_rs1 = !funct3[2];
          ctrl.imm     = {27'b0, rs1};             // zimm
          ctrl.rd_we   = 1'b1;
          ctrl.wb_sel  = WB_CSR;
          // CSRRW always writes and reads only when rd != 0.
          // CSRRS/CSRRC always read and write only when rs1/uimm != 0.
          ctrl.csr_wr  = (funct3[1:0] == 2'b01) || (rs1 != 5'd0);
          ctrl.csr_rd  = (funct3[1:0] != 2'b01) || (rd != 5'd0);
        end
      end

      default: ctrl.illegal = 1'b1;
    endcase

    // Instructions shorter than 32 bits (C extension) are not supported.
    if (instr[1:0] != 2'b11) ctrl.illegal = 1'b1;

    if (rd == 5'd0) ctrl.rd_we = 1'b0;

    // An illegal instruction must have no side effects.
    if (ctrl.illegal) begin
      ctrl.rd_we     = 1'b0;
      ctrl.mem_read  = 1'b0;
      ctrl.mem_write = 1'b0;
      ctrl.md_en     = 1'b0;
      ctrl.csr_op    = CSR_NONE;
      ctrl.csr_wr    = 1'b0;
      ctrl.csr_rd    = 1'b0;
      ctrl.br_op     = BR_NONE;
      ctrl.jal       = 1'b0;
      ctrl.jalr      = 1'b0;
      ctrl.fence_i   = 1'b0;
      ctrl.ecall     = 1'b0;
      ctrl.ebreak    = 1'b0;
      ctrl.mret      = 1'b0;
      ctrl.use_rs1   = 1'b0;
      ctrl.use_rs2   = 1'b0;
    end
  end

endmodule
