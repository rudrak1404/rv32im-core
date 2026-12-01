// tb_regfile.sv - self-checking test of rv_regfile.
//
// Random writes and reads against a model array. Checks that x0 always reads
// 0, that writes to x0 are dropped, and that a read of the register being
// written in the same cycle returns the new value (write-first bypass).

`timescale 1ns/1ps

module tb_regfile;

  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [4:0]  ra1, ra2, wa;
  logic [31:0] rd1, rd2, wd;
  logic        we;
  logic [31:0] model [32];
  longint      checks = 0;

  rv_regfile dut (.clk(clk), .rst_n(rst_n), .raddr1(ra1), .rdata1(rd1),
                  .raddr2(ra2), .rdata2(rd2), .we(we), .waddr(wa), .wdata(wd));

  function automatic logic [31:0] expect_read(logic [4:0] r);
    if (r == 5'd0) return 32'd0;
    if (we && wa == r) return wd;          // bypass
    return model[r];
  endfunction

  initial begin
    void'($urandom(32'h0bad_f11e));
    for (int i = 0; i < 32; i++) model[i] = 32'd0;
    we = 0; wa = 0; wd = 0; ra1 = 0; ra2 = 0;
    repeat (2) @(posedge clk);
    rst_n = 1'b1;

    for (int n = 0; n < 200000; n++) begin
      we  = ($urandom() % 4) != 0;
      wa  = 5'($urandom());
      wd  = $urandom();
      ra1 = (n % 5 == 0) ? wa : 5'($urandom());   // exercise the bypass often
      ra2 = (n % 7 == 0) ? 5'd0 : 5'($urandom());
      #1;
      if (rd1 !== expect_read(ra1) || rd2 !== expect_read(ra2)) begin
        $display("REGFILE MISMATCH n=%0d ra1=%0d rd1=%h exp=%h ra2=%0d rd2=%h exp=%h",
                 n, ra1, rd1, expect_read(ra1), ra2, rd2, expect_read(ra2));
        $fatal(1);
      end
      checks++;
      @(posedge clk);
      if (we && wa != 5'd0) model[wa] = wd;
    end

    $display("UNIT PASS tb_regfile checks=%0d", checks);
    $finish;
  end

endmodule
