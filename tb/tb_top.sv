// tb_top.sv - system testbench: the core with its memory, test exit, checks.
//
// Two configurations, chosen with the CACHED parameter (-GCACHED=0/1):
//   CACHED = 1  rv_top: core + I-cache + D-cache + AXI4-Lite master, and an
//               AXI4-Lite memory slave here, with optional random stalls on
//               every ready/valid it drives (+axi_stall)
//   CACHED = 0  rv_core alone with tightly coupled memories (one-cycle
//               synchronous reads, never waits)
// BPRED (-GBPRED=0/1) turns the branch predictor off or on; ICACHE_BYTES and
// DCACHE_BYTES set the cache sizes (tiny caches force constant evictions).
//
// Plain SystemVerilog with timing, so the same file runs under Verilator
// (--binary --timing) and Icarus (later, for gate-level simulation).
//
// Memory map
//   0x8000_0000 ..  RAM, 4 MB (MEM_WORDS), loaded from +hex=<file>
//   0x1000_0000     console: a byte store prints a character
//   0x1000_0010     scratch register (read/write, uncached): lets tests
//                   check uncached loads and their order with stores
//   tohost (+tohost=<hex address>, inside RAM): riscv-tests / Spike
//                   convention; 1 = pass, (n << 1) | 1 = fail with code n.
//
// The test ends when a store of a nonzero value to tohost retires (seen on
// RVFI, so the trace ends at the same instruction in both configurations).
// With caches the run continues until that store has also reached memory
// over AXI, so every older store is in RAM before the signature is dumped.
//
// Plusargs
//   +hex=<file>          program image, one 32-bit word per line, from 0x8000_0000
//   +tohost=<hex>        address of the tohost symbol
//   +max_cycles=<n>      timeout (default 2,000,000)
//   +trace=<file>        retire trace (same format as Spike --log-commits)
//   +vcd=<file>          waveform dump
//   +dump_window=<file>  CACHED only: dump the DUT's activity from the write
//                        of 0xC0DE0001 to the scratch register until the
//                        write of 0xC0DE0002, which ends the run (CoreMark
//                        built with -DPOWER_WINDOW marks its timed part so).
//                        The format is the build's: VCD, or SAIF when built
//                        with --trace-saif (make gl-power)
//   +signature=<file> +sig_begin=<hex> +sig_end=<hex>
//                        at the end, write the words in [begin, end) to <file>,
//                        one per line (riscv-arch-test / RISCOF signature)
//   +quiet               do not print the summary line on pass
//   +axi_stall=<0..100>  CACHED only: percent chance that the slave holds
//                        back each ready or valid in a cycle (default 0)
//   +axi_seed=<n>        seed for those stalls (default 1)
//
// Gate-level simulation (-DGATE_LEVEL, CACHED=1 only): the DUT is rv_chip,
// the netlist from place and route, which has no RVFI port. The test ends
// when a nonzero value is written to tohost over AXI, console characters
// come from the bus, and the per-instruction RVFI checks and the trace are
// off (RVFI is tied to zero); the tests' own pass/fail codes and the
// signatures still decide.

`timescale 1ns/1ps

module tb_top #(
  parameter int CACHED       = 1,
  parameter int BPRED        = 1,
  parameter int ICACHE_BYTES = 2048,
  parameter int DCACHE_BYTES = 2048
);

  localparam logic [31:0] BASE      = 32'h8000_0000;
  localparam int          MEM_WORDS = 1024 * 1024;        // 4 MB (riscv-arch-test jal-01 is 1.7 MB)
  localparam logic [31:0] CONSOLE   = 32'h1000_0000;
  localparam logic [31:0] SCRATCH   = 32'h1000_0010;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  // ------------------------------------------------------------------ RVFI
  logic        rvfi_valid, rvfi_trap, rvfi_halt, rvfi_intr;
  logic [63:0] rvfi_order;
  logic [31:0] rvfi_insn, rvfi_rs1_rdata, rvfi_rs2_rdata, rvfi_rd_wdata;
  logic [31:0] rvfi_pc_rdata, rvfi_pc_wdata, rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata;
  logic [4:0]  rvfi_rs1_addr, rvfi_rs2_addr, rvfi_rd_addr;
  logic [3:0]  rvfi_mem_rmask, rvfi_mem_wmask;
  logic [1:0]  rvfi_mode, rvfi_ixl;

  // ------------------------------------------------------------------ memory
  logic [31:0] mem [0:MEM_WORDS-1];

  function automatic logic in_ram(input logic [31:0] addr);
    return (addr >= BASE) && (addr < BASE + MEM_WORDS * 4);
  endfunction

  localparam int IDX_BITS = $clog2(MEM_WORDS);

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] data,
                                        input logic [3:0] be);
    for (int b = 0; b < 4; b++)
      if (be[b]) old[8*b +: 8] = data[8*b +: 8];
    return old;
  endfunction

  logic [31:0] tohost_addr;
  bit          bus_tohost;          // CACHED: a nonzero tohost store reached RAM
  logic [31:0] bus_exit_value;      //   the value written
  logic [31:0] scratch;             // the scratch register
  longint      cycles, retired;
  string       window_file;         // +dump_window
  bit          window_on;
  longint      window_start;

  if (CACHED != 0) begin : g_cached
    // ---------------------------------------------------------------- DUT
    logic        awvalid, awready, wvalid, wready, bvalid, bready;
    logic        arvalid, arready, rvalid, rready;
    logic [31:0] awaddr, wdata, araddr, rdata;
    logic [3:0]  wstrb;
    logic [2:0]  awprot, arprot;
    logic [1:0]  bresp, rresp;

`ifdef GATE_LEVEL
    // the place-and-route netlist (512-byte caches, predictor on, no RVFI)
    rv_chip dut (
      .clk (clk), .rst_n (rst_n),
      .m_awvalid (awvalid), .m_awready (awready), .m_awaddr (awaddr), .m_awprot (awprot),
      .m_wvalid  (wvalid),  .m_wready  (wready),  .m_wdata  (wdata),  .m_wstrb  (wstrb),
      .m_bvalid  (bvalid),  .m_bready  (bready),  .m_bresp  (bresp),
      .m_arvalid (arvalid), .m_arready (arready), .m_araddr (araddr), .m_arprot (arprot),
      .m_rvalid  (rvalid),  .m_rready  (rready),  .m_rdata  (rdata),  .m_rresp  (rresp)
    );
    assign {rvfi_valid, rvfi_trap, rvfi_halt, rvfi_intr, rvfi_order, rvfi_insn,
            rvfi_rs1_rdata, rvfi_rs2_rdata, rvfi_rd_wdata, rvfi_pc_rdata, rvfi_pc_wdata,
            rvfi_mem_addr, rvfi_mem_rdata, rvfi_mem_wdata, rvfi_rs1_addr, rvfi_rs2_addr,
            rvfi_rd_addr, rvfi_mem_rmask, rvfi_mem_wmask, rvfi_mode, rvfi_ixl} = '0;
`else
    rv_top #(.RESET_PC(BASE), .BPRED(BPRED != 0),
             .ICACHE_BYTES(ICACHE_BYTES), .DCACHE_BYTES(DCACHE_BYTES)) dut (
      .clk (clk), .rst_n (rst_n),
      .m_awvalid (awvalid), .m_awready (awready), .m_awaddr (awaddr), .m_awprot (awprot),
      .m_wvalid  (wvalid),  .m_wready  (wready),  .m_wdata  (wdata),  .m_wstrb  (wstrb),
      .m_bvalid  (bvalid),  .m_bready  (bready),  .m_bresp  (bresp),
      .m_arvalid (arvalid), .m_arready (arready), .m_araddr (araddr), .m_arprot (arprot),
      .m_rvalid  (rvalid),  .m_rready  (rready),  .m_rdata  (rdata),  .m_rresp  (rresp),
      .rvfi_valid (rvfi_valid), .rvfi_order (rvfi_order), .rvfi_insn (rvfi_insn),
      .rvfi_trap (rvfi_trap), .rvfi_halt (rvfi_halt), .rvfi_intr (rvfi_intr),
      .rvfi_mode (rvfi_mode), .rvfi_ixl (rvfi_ixl),
      .rvfi_rs1_addr (rvfi_rs1_addr), .rvfi_rs2_addr (rvfi_rs2_addr),
      .rvfi_rs1_rdata (rvfi_rs1_rdata), .rvfi_rs2_rdata (rvfi_rs2_rdata),
      .rvfi_rd_addr (rvfi_rd_addr), .rvfi_rd_wdata (rvfi_rd_wdata),
      .rvfi_pc_rdata (rvfi_pc_rdata), .rvfi_pc_wdata (rvfi_pc_wdata),
      .rvfi_mem_addr (rvfi_mem_addr), .rvfi_mem_rmask (rvfi_mem_rmask),
      .rvfi_mem_wmask (rvfi_mem_wmask), .rvfi_mem_rdata (rvfi_mem_rdata),
      .rvfi_mem_wdata (rvfi_mem_wdata)
    );
`endif

    // ---------------------------------------------------------------- AXI slave
    // One read and one write at a time (all the master ever issues). Each
    // ready or valid the slave drives can be held back for a random number
    // of cycles; once a valid is raised it stays until its handshake.
    int unsigned stall_pct;
    logic [63:0] rng;
    initial begin
      longint unsigned seed;
      if (!$value$plusargs("axi_stall=%d", stall_pct)) stall_pct = 0;
      if (!$value$plusargs("axi_seed=%d", seed)) seed = 1;
      rng = 64'h9E37_79B9_7F4A_7C15 ^ seed;
    end

    // xorshift64, advanced every cycle in the slave's always block
    logic [63:0] r1, r2, r3;
    assign r1 = rng ^ (rng << 13);
    assign r2 = r1 ^ (r1 >> 7);
    assign r3 = r2 ^ (r2 << 17);

    // Stall decision k (0..7) uses its own 7 bits of the current value.
    function automatic bit hold(input int k);
      return (stall_pct != 0) && (int'(rng[7*k +: 7]) * 100 < int'(stall_pct) * 128);
    endfunction

    logic        ar_busy;
    logic [31:0] ar_addr;
    logic        aw_got, w_got;
    logic [31:0] aw_addr, w_data;
    logic [3:0]  w_strb;
    logic [31:0] ar_off, aw_off;
    logic [IDX_BITS-1:0] ar_idx, aw_idx;
    assign ar_off = ar_addr - BASE;
    assign aw_off = aw_addr - BASE;
    assign ar_idx = ar_off[IDX_BITS+1:2];
    assign aw_idx = aw_off[IDX_BITS+1:2];

    always @(posedge clk) begin
      rng <= r3;
      if (!rst_n) begin
        arready    <= 1'b0;
        rvalid     <= 1'b0;
        rdata      <= '0;
        rresp      <= 2'b00;
        ar_busy    <= 1'b0;
        awready    <= 1'b0;
        wready     <= 1'b0;
        bvalid     <= 1'b0;
        bresp      <= 2'b00;
        aw_got     <= 1'b0;
        w_got      <= 1'b0;
        bus_tohost <= 1'b0;
        scratch    <= '0;
      end else begin
        // read address
        if (arvalid && arready) begin
          ar_busy <= 1'b1;
          ar_addr <= araddr;
          arready <= 1'b0;
        end else if (!ar_busy && !rvalid) begin
          arready <= !hold(0);
        end
        // read data
        if (rvalid && rready) rvalid <= 1'b0;
        if (ar_busy && !rvalid && !hold(1)) begin
          rvalid  <= 1'b1;
          ar_busy <= 1'b0;
          rdata   <= in_ram(ar_addr) ? mem[ar_idx] :
                     (ar_addr == SCRATCH) ? scratch : 32'h0000_0000;
          rresp   <= (in_ram(ar_addr) || ar_addr == SCRATCH) ? 2'b00 : 2'b11;   // DECERR
        end

        // write address and data, accepted independently
        if (awvalid && awready) begin
          aw_got  <= 1'b1;
          aw_addr <= awaddr;
          awready <= 1'b0;
        end else if (!aw_got && !bvalid) begin
          awready <= !hold(2);
        end
        if (wvalid && wready) begin
          w_got  <= 1'b1;
          w_data <= wdata;
          w_strb <= wstrb;
          wready <= 1'b0;
        end else if (!w_got && !bvalid) begin
          wready <= !hold(3);
        end
        // write response: perform the write, then respond
        if (bvalid && bready) bvalid <= 1'b0;
        if (aw_got && w_got && !bvalid && !hold(4)) begin
          if (in_ram(aw_addr)) mem[aw_idx] <= merge(mem[aw_idx], w_data, w_strb);
          if (aw_addr == SCRATCH) scratch <= merge(scratch, w_data, w_strb);
          // +dump_window: activity dump between two marker writes
          if (aw_addr == SCRATCH && w_data == 32'hC0DE_0001 && window_file != "" && !window_on) begin
            window_on    <= 1'b1;
            window_start <= cycles;
            $dumpfile(window_file);
            $dumpvars(0, dut);
          end
          if (aw_addr == SCRATCH && w_data == 32'hC0DE_0002 && window_on) begin
            $display("DUMP WINDOW cycles=%0d", cycles - window_start);
            $finish;
          end
          if (aw_addr == {tohost_addr[31:2], 2'b00} && w_data != 32'd0) begin
            bus_tohost     <= 1'b1;
            bus_exit_value <= w_data;
          end
`ifdef GATE_LEVEL
          if (aw_addr == CONSOLE && w_strb[0]) $write("%c", w_data[7:0]);
`endif
          bvalid <= 1'b1;
          bresp  <= (in_ram(aw_addr) || aw_addr == CONSOLE || aw_addr == SCRATCH) ? 2'b00 : 2'b11;
          aw_got <= 1'b0;
          w_got  <= 1'b0;
        end
      end
    end

    // AXI4-Lite master rules: a valid, once raised, holds with stable payload
    // until its handshake.
    logic        p_arvalid, p_awvalid, p_wvalid;
    logic [31:0] p_araddr, p_awaddr, p_wdata;
    always @(posedge clk) begin
      p_arvalid <= arvalid && !arready && rst_n;
      p_awvalid <= awvalid && !awready && rst_n;
      p_wvalid  <= wvalid  && !wready  && rst_n;
      p_araddr  <= araddr;
      p_awaddr  <= awaddr;
      p_wdata   <= wdata;
      if (p_arvalid && (!arvalid || araddr != p_araddr)) begin
        $display("ERROR: AXI ARVALID dropped or ARADDR changed before ARREADY");
        $fatal(1);
      end
      if (p_awvalid && (!awvalid || awaddr != p_awaddr)) begin
        $display("ERROR: AXI AWVALID dropped or AWADDR changed before AWREADY");
        $fatal(1);
      end
      if (p_wvalid && (!wvalid || wdata != p_wdata)) begin
        $display("ERROR: AXI WVALID dropped or WDATA changed before WREADY");
        $fatal(1);
      end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    logic unused_prot;
    assign unused_prot = ^{awprot, arprot};
    /* verilator lint_on UNUSEDSIGNAL */

  end else begin : g_tcm
`ifdef GATE_LEVEL
    initial $fatal(1, "tb_top: GATE_LEVEL needs CACHED=1 (the netlist is the cached system)");
`endif
    // ---------------------------------------------------------------- DUT
    logic [31:0] imem_addr, imem_rdata;
    logic        dmem_req, dmem_we, fence_i;
    logic [3:0]  dmem_be;
    logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;

    rv_core #(.RESET_PC(BASE), .BPRED(BPRED != 0)) dut (
      .clk            (clk),
      .rst_n          (rst_n),
      .imem_addr      (imem_addr),
      .imem_rdata     (imem_rdata),
      .imem_wait      (1'b0),
      .dmem_req       (dmem_req),
      .dmem_we        (dmem_we),
      .dmem_be        (dmem_be),
      .dmem_addr      (dmem_addr),
      .dmem_wdata     (dmem_wdata),
      .dmem_rdata     (dmem_rdata),
      .dmem_wait      (1'b0),
      .fence_i        (fence_i),
      .ev_icache_miss (1'b0),
      .ev_dcache_miss (1'b0),
      .rvfi_valid (rvfi_valid), .rvfi_order (rvfi_order), .rvfi_insn (rvfi_insn),
      .rvfi_trap (rvfi_trap), .rvfi_halt (rvfi_halt), .rvfi_intr (rvfi_intr),
      .rvfi_mode (rvfi_mode), .rvfi_ixl (rvfi_ixl),
      .rvfi_rs1_addr (rvfi_rs1_addr), .rvfi_rs2_addr (rvfi_rs2_addr),
      .rvfi_rs1_rdata (rvfi_rs1_rdata), .rvfi_rs2_rdata (rvfi_rs2_rdata),
      .rvfi_rd_addr (rvfi_rd_addr), .rvfi_rd_wdata (rvfi_rd_wdata),
      .rvfi_pc_rdata (rvfi_pc_rdata), .rvfi_pc_wdata (rvfi_pc_wdata),
      .rvfi_mem_addr (rvfi_mem_addr), .rvfi_mem_rmask (rvfi_mem_rmask),
      .rvfi_mem_wmask (rvfi_mem_wmask), .rvfi_mem_rdata (rvfi_mem_rdata),
      .rvfi_mem_wdata (rvfi_mem_wdata)
    );

    // ---------------------------------------------------------------- TCM
    logic [IDX_BITS-1:0] i_idx, d_idx;
    logic [31:0]         i_off, d_off;
    assign i_off = imem_addr - BASE;
    assign d_off = dmem_addr - BASE;
    assign i_idx = i_off[IDX_BITS+1:2];
    assign d_idx = d_off[IDX_BITS+1:2];

    // Synchronous reads on both ports; a write and a fetch of the same word
    // in the same cycle return the old word to the fetch (FENCE.I covers it).
    always @(posedge clk) begin
      imem_rdata <= in_ram(imem_addr) ? mem[i_idx] : 32'h0000_0000;
      if (!rst_n) scratch <= '0;
      if (dmem_req) begin
        if (dmem_we) begin
          if (in_ram(dmem_addr))
            mem[d_idx] <= merge(mem[d_idx], dmem_wdata, dmem_be);
          if ({dmem_addr[31:2], 2'b00} == SCRATCH)
            scratch <= merge(scratch, dmem_wdata, dmem_be);
        end else begin
          dmem_rdata <= in_ram(dmem_addr) ? mem[d_idx] :
                        ({dmem_addr[31:2], 2'b00} == SCRATCH) ? scratch : 32'h0000_0000;
        end
      end
    end

    assign bus_tohost = 1'b1;     // stores reach the TCM before they retire

    /* verilator lint_off UNUSEDSIGNAL */
    logic unused_fence;
    assign unused_fence = fence_i;
    /* verilator lint_on UNUSEDSIGNAL */
  end

  // ------------------------------------------------------------------ run control
  longint      max_cycles;
  longint      end_cycles, end_retired;
  int          trace_fd;
  string       hex_file, trace_file, vcd_file, sig_file;
  logic [31:0] sig_begin, sig_end;
  bit          quiet;
  bit          exit_seen;            // the tohost store has retired
  logic [31:0] exit_value;

  initial begin
    for (int i = 0; i < MEM_WORDS; i++) mem[i] = 32'h0000_0000;
    if (!$value$plusargs("hex=%s", hex_file)) begin
      $display("tb_top: missing +hex=<file>");
      $fatal(1);
    end
    $readmemh(hex_file, mem);
    if (!$value$plusargs("tohost=%h", tohost_addr)) tohost_addr = 32'hFFFF_FFFF;
    if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 2_000_000;
    quiet    = $test$plusargs("quiet");
    if (!$value$plusargs("signature=%s", sig_file)) sig_file = "";
    if (!$value$plusargs("sig_begin=%h", sig_begin)) sig_begin = 32'd0;
    if (!$value$plusargs("sig_end=%h", sig_end)) sig_end = 32'd0;
    trace_fd = 0;
    if ($value$plusargs("trace=%s", trace_file)) trace_fd = $fopen(trace_file, "w");
    if ($value$plusargs("vcd=%s", vcd_file)) begin
      $dumpfile(vcd_file);
      $dumpvars(0, tb_top);
    end
    if (!$value$plusargs("dump_window=%s", window_file)) window_file = "";
    window_on = 1'b0;
    cycles    = 0;
    retired   = 0;
    exit_seen = 1'b0;
    repeat (3) @(posedge clk);
    rst_n = 1'b1;
  end

  task automatic write_signature();
    int fd;
    fd = $fopen(sig_file, "w");
    for (logic [31:0] a = sig_begin; a < sig_end; a += 4)
      $fdisplay(fd, "%08h", mem[(a - BASE) >> 2]);
    $fclose(fd);
  endtask

  task automatic finish_run(input bit pass, input logic [31:0] code);
    if (trace_fd != 0) $fclose(trace_fd);
    if (sig_file != "") write_signature();
    if (pass) begin
      if (!quiet)
        $display("PASS cycles=%0d instret=%0d cpi=%0.3f", end_cycles, end_retired,
                 (end_retired == 0) ? 0.0 : real'(end_cycles) / real'(end_retired));
      $finish;
    end else begin
      $display("FAIL code=%0d cycles=%0d instret=%0d", code, end_cycles, end_retired);
      $fatal(1);
    end
  endtask

  // Stores as they retire: console output and the tohost exit.
  logic is_store;
  assign is_store = rvfi_valid && !rvfi_trap && (rvfi_mem_wmask != 4'd0);

  always @(posedge clk) begin
    if (rst_n) begin
      cycles <= cycles + 1;
      if (cycles >= max_cycles) begin
        $display("TIMEOUT after %0d cycles (last pc 0x%08h)", cycles, rvfi_pc_rdata);
        $fatal(1);
      end

      // the core never halts (RVFI: rvfi_halt only for a halting instruction)
      if (rvfi_valid && rvfi_halt) begin
        $display("ERROR: rvfi_halt set at pc 0x%08h", rvfi_pc_rdata);
        $fatal(1);
      end
      if (is_store && rvfi_mem_addr == CONSOLE && rvfi_mem_wmask[0])
        $write("%c", rvfi_mem_wdata[7:0]);
      if (is_store && !exit_seen && rvfi_mem_addr == {tohost_addr[31:2], 2'b00} &&
          rvfi_mem_wdata != 32'd0) begin
        exit_seen   <= 1'b1;
        exit_value  <= rvfi_mem_wdata;
        end_cycles  <= cycles + 1;
        end_retired <= retired + 1;
      end
`ifdef GATE_LEVEL
      // no RVFI: the exit is the tohost write on the bus (instret unknown)
      if (bus_tohost && !exit_seen) begin
        exit_seen   <= 1'b1;
        exit_value  <= bus_exit_value;
        end_cycles  <= cycles;
        end_retired <= 0;
      end
`endif
      if (exit_seen && bus_tohost) finish_run(exit_value == 32'd1, exit_value >> 1);
    end
  end

  // ------------------------------------------------------------------ retire trace
  // Same format as Spike's --log-commits: byte address of the access, store
  // value at its access size. Trapped instructions (which Spike does not log)
  // are marked "trap" so the comparison can skip them. The trace ends with
  // the tohost store.
  function automatic int first_lane(input logic [3:0] m);
    for (int i = 0; i < 4; i++) if (m[i]) return i;
    return 0;
  endfunction

  function automatic string trace_line();
    string       line;
    int          o, n;
    logic [31:0] v;
    line = $sformatf("core   0: 3 0x%08h (0x%08h)", rvfi_pc_rdata, rvfi_insn);
    if (rvfi_trap) return {line, " trap"};
    // Spike pads the register number to two characters ("x5  ", "x10 ").
    // (Verilator carries a "-" flag over to later specifiers in the same
    // format string, so the padding is added by hand.)
    if (rvfi_rd_addr != 5'd0)
      line = {line, $sformatf(" x%0d", rvfi_rd_addr), (rvfi_rd_addr < 10) ? "  " : " ",
              $sformatf("0x%08h", rvfi_rd_wdata)};
    if (rvfi_mem_rmask != 4'd0)
      line = {line, $sformatf(" mem 0x%08h", rvfi_mem_addr + first_lane(rvfi_mem_rmask))};
    if (rvfi_mem_wmask != 4'd0) begin
      o = first_lane(rvfi_mem_wmask);
      n = $countones(rvfi_mem_wmask);
      v = rvfi_mem_wdata >> (8 * o);
      if (n == 1)      line = {line, $sformatf(" mem 0x%08h 0x%02h", rvfi_mem_addr + o, v[7:0])};
      else if (n == 2) line = {line, $sformatf(" mem 0x%08h 0x%04h", rvfi_mem_addr + o, v[15:0])};
      else             line = {line, $sformatf(" mem 0x%08h 0x%08h", rvfi_mem_addr + o, v)};
    end
    return line;
  endfunction

  // ------------------------------------------------------------------ retire checks
  // Shadow register file built from the retire trace. Every reported source
  // operand must equal the architectural value, and every retired PC must
  // follow the previous instruction's next PC.
  logic [31:0] shadow [32];
  logic [31:0] expect_pc;
  initial begin
    for (int i = 0; i < 32; i++) shadow[i] = 32'd0;
    expect_pc = BASE;
  end

  always @(posedge clk) begin
    if (rst_n && rvfi_valid) begin
      if (!rvfi_trap) retired <= retired + 1;

      if (rvfi_pc_rdata != expect_pc) begin
        $display("ERROR: pc 0x%08h retired, expected 0x%08h", rvfi_pc_rdata, expect_pc);
        $fatal(1);
      end
      expect_pc <= rvfi_pc_wdata;

      if (rvfi_rs1_addr != 5'd0 && rvfi_rs1_rdata != shadow[rvfi_rs1_addr]) begin
        $display("ERROR: pc 0x%08h rs1 x%0d = 0x%08h, architectural value 0x%08h",
                 rvfi_pc_rdata, rvfi_rs1_addr, rvfi_rs1_rdata, shadow[rvfi_rs1_addr]);
        $fatal(1);
      end
      if (rvfi_rs2_addr != 5'd0 && rvfi_rs2_rdata != shadow[rvfi_rs2_addr]) begin
        $display("ERROR: pc 0x%08h rs2 x%0d = 0x%08h, architectural value 0x%08h",
                 rvfi_pc_rdata, rvfi_rs2_addr, rvfi_rs2_rdata, shadow[rvfi_rs2_addr]);
        $fatal(1);
      end
      if (rvfi_rd_addr != 5'd0) shadow[rvfi_rd_addr] <= rvfi_rd_wdata;

      // RVFI sanity: x0 is never reported as written.
      if (rvfi_rd_addr == 5'd0 && rvfi_rd_wdata != 32'd0) begin
        $display("ERROR: rd_wdata nonzero with rd_addr == 0 at pc 0x%08h", rvfi_pc_rdata);
        $fatal(1);
      end

      if (trace_fd != 0 && !exit_seen) $fdisplay(trace_fd, "%s", trace_line());
    end
  end

endmodule
