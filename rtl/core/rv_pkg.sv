// rv_pkg.sv - shared types and constants for the RV32IM core.
//
// Kept to the SystemVerilog subset that Verilator, Icarus and Yosys (or sv2v)
// all accept: packed structs, typedef'd enums, localparams. No interfaces.

package rv_pkg;

  // --------------------------------------------------------------------------
  // Opcodes (instr[6:0])
  // --------------------------------------------------------------------------
  localparam logic [6:0] OPC_LUI      = 7'b0110111;
  localparam logic [6:0] OPC_AUIPC    = 7'b0010111;
  localparam logic [6:0] OPC_JAL      = 7'b1101111;
  localparam logic [6:0] OPC_JALR     = 7'b1100111;
  localparam logic [6:0] OPC_BRANCH   = 7'b1100011;
  localparam logic [6:0] OPC_LOAD     = 7'b0000011;
  localparam logic [6:0] OPC_STORE    = 7'b0100011;
  localparam logic [6:0] OPC_OP_IMM   = 7'b0010011;
  localparam logic [6:0] OPC_OP       = 7'b0110011;
  localparam logic [6:0] OPC_MISC_MEM = 7'b0001111;
  localparam logic [6:0] OPC_SYSTEM   = 7'b1110011;

  // --------------------------------------------------------------------------
  // ALU operations
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ALU_ADD, ALU_SUB, ALU_SLL, ALU_SLT, ALU_SLTU,
    ALU_XOR, ALU_SRL, ALU_SRA, ALU_OR,  ALU_AND,
    ALU_PASS_B   // result = operand B (LUI)
  } alu_op_e;

  typedef enum logic [1:0] { OPA_RS1, OPA_PC, OPA_ZERO } op_a_sel_e;
  typedef enum logic [0:0] { OPB_RS2, OPB_IMM } op_b_sel_e;

  // Branch / jump kind, resolved in EX.
  typedef enum logic [2:0] {
    BR_NONE, BR_BEQ, BR_BNE, BR_BLT, BR_BGE, BR_BLTU, BR_BGEU
  } br_op_e;

  // Memory access size (funct3[1:0]); funct3[2] = unsigned load.
  typedef enum logic [1:0] { MEM_B = 2'd0, MEM_H = 2'd1, MEM_W = 2'd2 } mem_size_e;

  // Multiply / divide (funct3 of the M extension).
  typedef enum logic [2:0] {
    MD_MUL, MD_MULH, MD_MULHSU, MD_MULHU, MD_DIV, MD_DIVU, MD_REM, MD_REMU
  } md_op_e;

  // CSR operation (funct3[1:0]); funct3[2] selects the immediate form.
  typedef enum logic [1:0] { CSR_NONE = 2'd0, CSR_RW = 2'd1, CSR_RS = 2'd2, CSR_RC = 2'd3 } csr_op_e;

  // Which unit produces the value written to rd.
  typedef enum logic [2:0] { WB_ALU, WB_PC4, WB_MEM, WB_MUL, WB_DIV, WB_CSR } wb_sel_e;

  // --------------------------------------------------------------------------
  // Decoded control bundle, produced in ID and carried down the pipe.
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        rd_we;      // writes rd (already 0 when rd == x0)
    logic [4:0]  rd;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic        use_rs1;    // instruction reads rs1 (for hazard detection)
    logic        use_rs2;
    logic [31:0] imm;
    alu_op_e     alu_op;
    op_a_sel_e   op_a_sel;
    op_b_sel_e   op_b_sel;
    br_op_e      br_op;
    logic        jal;
    logic        jalr;
    logic        mem_read;
    logic        mem_write;
    mem_size_e   mem_size;
    logic        mem_unsigned;
    logic        md_en;      // M extension instruction
    md_op_e      md_op;
    csr_op_e     csr_op;
    logic        csr_imm;    // CSRRWI / CSRRSI / CSRRCI
    logic        csr_wr;     // the CSR is written (rs1/uimm != 0, or CSRRW)
    logic        csr_rd;     // the CSR is read (rd != 0, or not CSRRW)
    logic [11:0] csr_addr;
    wb_sel_e     wb_sel;
    logic        illegal;
    logic        ecall;
    logic        ebreak;
    logic        mret;
    logic        fence_i;
  } ctrl_t;

  // --------------------------------------------------------------------------
  // Exception causes (mcause, interrupt bit = 0)
  // --------------------------------------------------------------------------
  localparam logic [4:0] CAUSE_MISALIGNED_FETCH = 5'd0;
  localparam logic [4:0] CAUSE_ILLEGAL_INSN     = 5'd2;
  localparam logic [4:0] CAUSE_BREAKPOINT       = 5'd3;
  localparam logic [4:0] CAUSE_MISALIGNED_LOAD  = 5'd4;
  localparam logic [4:0] CAUSE_MISALIGNED_STORE = 5'd6;
  localparam logic [4:0] CAUSE_ECALL_M          = 5'd11;

  // --------------------------------------------------------------------------
  // CSR addresses
  // --------------------------------------------------------------------------
  localparam logic [11:0] CSR_MSTATUS   = 12'h300;
  localparam logic [11:0] CSR_MISA      = 12'h301;
  localparam logic [11:0] CSR_MIE       = 12'h304;
  localparam logic [11:0] CSR_MTVEC     = 12'h305;
  localparam logic [11:0] CSR_MSTATUSH  = 12'h310;
  localparam logic [11:0] CSR_MCOUNTINHIBIT = 12'h320;
  localparam logic [11:0] CSR_MSCRATCH  = 12'h340;
  localparam logic [11:0] CSR_MEPC      = 12'h341;
  localparam logic [11:0] CSR_MCAUSE    = 12'h342;
  localparam logic [11:0] CSR_MTVAL     = 12'h343;
  localparam logic [11:0] CSR_MIP       = 12'h344;
  localparam logic [11:0] CSR_MCYCLE    = 12'hB00;
  localparam logic [11:0] CSR_MINSTRET  = 12'hB02;
  localparam logic [11:0] CSR_MCYCLEH   = 12'hB80;
  localparam logic [11:0] CSR_MINSTRETH = 12'hB82;
  localparam logic [11:0] CSR_CYCLE     = 12'hC00;
  localparam logic [11:0] CSR_INSTRET   = 12'hC02;
  localparam logic [11:0] CSR_CYCLEH    = 12'hC80;
  localparam logic [11:0] CSR_INSTRETH  = 12'hC82;
  localparam logic [11:0] CSR_MVENDORID = 12'hF11;
  localparam logic [11:0] CSR_MARCHID   = 12'hF12;
  localparam logic [11:0] CSR_MIMPID    = 12'hF13;
  localparam logic [11:0] CSR_MHARTID   = 12'hF14;

  // misa: MXL = 1 (32-bit), extensions I and M.
  localparam logic [31:0] MISA_VALUE = 32'h4000_1100;

endpackage
