// tb_muldiv.sv - self-checking test of rv_mul and rv_div.
//
// Multiplier: results are checked one cycle after the operands are applied,
// with a new operation every cycle (fully pipelined), plus a hold check.
// Divider: every operation is checked against the RISC-V definition,
// including x/0 and -2^31/-1, and the latency is checked exactly: `busy` for
// 32 cycles after `start`, then `done` until `ack`. A kill in mid-operation
// must return the unit to idle.

`timescale 1ns/1ps

module tb_muldiv;
  import rv_pkg::*;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  longint checks = 0;

  // ------------------------------------------------------------------ reference
  function automatic logic [31:0] ref_md(md_op_e o, logic [31:0] x, logic [31:0] z);
    longint sx, sz, ux, uz, p;
    sx = longint'($signed(x));  sz = longint'($signed(z));
    ux = longint'({32'd0, x});  uz = longint'({32'd0, z});
    case (o)
      MD_MUL:    begin p = sx * sz; return p[31:0];  end
      MD_MULH:   begin p = sx * sz; return p[63:32]; end
      MD_MULHSU: begin p = sx * uz; return p[63:32]; end
      MD_MULHU:  begin p = ux * uz; return p[63:32]; end
      MD_DIV:    begin
        if (z == 0) return 32'hFFFF_FFFF;
        if (x == 32'h8000_0000 && z == 32'hFFFF_FFFF) return 32'h8000_0000;
        p = sx / sz; return p[31:0];
      end
      MD_DIVU:   begin
        if (z == 0) return 32'hFFFF_FFFF;
        p = ux / uz; return p[31:0];
      end
      MD_REM:    begin
        if (z == 0) return x;
        if (x == 32'h8000_0000 && z == 32'hFFFF_FFFF) return 32'h0;
        p = sx % sz; return p[31:0];
      end
      MD_REMU:   begin
        if (z == 0) return x;
        p = ux % uz; return p[31:0];
      end
      default: return 32'hx;
    endcase
  endfunction

  localparam int NC = 10;
  logic [31:0] corners [NC] = '{32'h0, 32'h1, 32'hFFFF_FFFF, 32'h8000_0000,
                                32'h7FFF_FFFF, 32'h8000_0001, 32'h0000_FFFF,
                                32'hFFFF_0000, 32'h0001_0000, 32'h0000_0003};

  // ------------------------------------------------------------------ multiplier
  logic        mul_en;
  md_op_e      mul_op;
  logic [31:0] mul_a, mul_b, mul_y;

  rv_mul u_mul (.clk(clk), .rst_n(rst_n), .en(mul_en), .valid(1'b1), .op(mul_op),
                .a(mul_a), .b(mul_b), .result(mul_y));

  // One operation per cycle with en held high: each result is checked right
  // after the clock edge that moves it into stage 2, while the next operation
  // is already being applied (fully pipelined).
  md_op_e      last_op;
  logic [31:0] last_a, last_b;

  task automatic mul_push(md_op_e o, logic [31:0] x, logic [31:0] z);
    mul_op = o; mul_a = x; mul_b = z; mul_en = 1'b1;
    @(posedge clk); #1;
    if (mul_y !== ref_md(o, x, z)) begin
      $display("MUL MISMATCH op=%s a=%h b=%h got=%h exp=%h", o.name(), x, z, mul_y, ref_md(o, x, z));
      $fatal(1);
    end
    last_op = o; last_a = x; last_b = z;
    checks++;
  endtask

  task automatic mul_hold_check();
    // With en low the stage-2 output must not change.
    mul_en = 1'b0; mul_a = $urandom(); mul_b = $urandom(); mul_op = MD_MULHU;
    @(posedge clk); #1;
    if (mul_y !== ref_md(last_op, last_a, last_b)) begin
      $display("MUL HOLD FAILED");
      $fatal(1);
    end
    checks++;
  endtask

  // ------------------------------------------------------------------ divider
  logic        div_start, div_kill, div_ack, div_busy, div_done;
  md_op_e      div_op;
  logic [31:0] div_a, div_b, div_y;

  rv_div u_div (.clk(clk), .rst_n(rst_n), .start(div_start), .kill(div_kill),
                .ack(div_ack), .op(div_op), .a(div_a), .b(div_b),
                .busy(div_busy), .done(div_done), .result(div_y));

  task automatic div_one(md_op_e o, logic [31:0] x, logic [31:0] z);
    int busy_cycles;
    div_op = o; div_a = x; div_b = z; div_start = 1'b1;
    @(posedge clk); #1;
    div_start = 1'b0;
    // Operands may change after start without affecting the result.
    div_a = $urandom(); div_b = $urandom();
    busy_cycles = 0;
    while (div_busy) begin
      busy_cycles++;
      @(posedge clk); #1;
    end
    if (busy_cycles != 32 || !div_done) begin
      $display("DIV LATENCY busy_cycles=%0d done=%b", busy_cycles, div_done);
      $fatal(1);
    end
    if (div_y !== ref_md(o, x, z)) begin
      $display("DIV MISMATCH op=%s a=%h b=%h got=%h exp=%h", o.name(), x, z, div_y, ref_md(o, x, z));
      $fatal(1);
    end
    // done holds until ack
    @(posedge clk); #1;
    if (!div_done) begin
      $display("DIV DONE DROPPED BEFORE ACK");
      $fatal(1);
    end
    div_ack = 1'b1;
    @(posedge clk); #1;
    div_ack = 1'b0;
    if (div_done || div_busy) begin
      $display("DIV NOT IDLE AFTER ACK");
      $fatal(1);
    end
    checks++;
  endtask

  initial begin
    void'($urandom(32'h00d1_d1de));
    mul_en = 0; mul_op = MD_MUL; mul_a = 0; mul_b = 0;
    div_start = 0; div_kill = 0; div_ack = 0; div_op = MD_DIV; div_a = 0; div_b = 0;
    repeat (2) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk); #1;

    for (int o = 0; o < 4; o++)
      for (int i = 0; i < NC; i++)
        for (int j = 0; j < NC; j++)
          mul_push(md_op_e'(o), corners[i], corners[j]);
    for (int n = 0; n < 100000; n++)
      mul_push(md_op_e'(n % 4), $urandom(), $urandom());
    mul_hold_check();

    for (int o = 4; o < 8; o++)
      for (int i = 0; i < NC; i++)
        for (int j = 0; j < NC; j++)
          div_one(md_op_e'(o), corners[i], corners[j]);
    for (int n = 0; n < 4000; n++) begin
      logic [31:0] x, z;
      x = $urandom();
      z = $urandom() >> ($urandom() % 32);        // spread divisor sizes
      div_one(md_op_e'(4 + n % 4), x, z);
    end

    // Kill in mid-operation.
    div_op = MD_DIV; div_a = 100; div_b = 7; div_start = 1'b1;
    @(posedge clk); #1;
    div_start = 1'b0;
    repeat (5) @(posedge clk);
    #1 div_kill = 1'b1;
    @(posedge clk); #1;
    div_kill = 1'b0;
    if (div_busy || div_done) begin
      $display("DIV KILL FAILED");
      $fatal(1);
    end
    div_one(MD_REM, 100, 7);

    $display("UNIT PASS tb_muldiv checks=%0d", checks);
    $finish;
  end

endmodule
