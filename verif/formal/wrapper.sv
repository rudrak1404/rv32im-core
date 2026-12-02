// rvfi_wrapper - rv_core inside riscv-formal.
//
// The core alone (the tightly coupled memory build, no caches or AXI): every
// value it reads from outside is chosen freely by the solver in every cycle,
// so the proofs hold for any instruction stream, any load data and any
// pattern of wait states:
//   imem_rdata, dmem_rdata   instruction words and load data
//   imem_wait,  dmem_wait    memory wait states (freeze IF..MEM)
//   ev_*_miss                cache-miss events (feed only mhpmcounter5/6)
//
// The multiplier and divider are built with RISCV_FORMAL_ALTOPS (see
// rv_mul.sv and rv_div.sv): riscv-formal's stand-in formulas replace the
// arithmetic, which tb/unit/tb_muldiv checks instead.
//
// Defines:
//   RV_FORMAL_NO_BPRED       prove the BPRED = 0 build
//   RISCV_FORMAL_FAIRNESS    set by riscv-formal for the liveness and hang
//                            checks: the memories may not stall forever

module rvfi_wrapper (
  input clock,
  input reset,
  `RVFI_OUTPUTS
  `RVFI_BUS_OUTPUTS
);
  (* keep *) `rvformal_rand_reg [31:0] imem_rdata;
  (* keep *) `rvformal_rand_reg        imem_wait;
  (* keep *) `rvformal_rand_reg [31:0] dmem_rdata;
  (* keep *) `rvformal_rand_reg        dmem_wait;
  (* keep *) `rvformal_rand_reg        ev_icache_miss;
  (* keep *) `rvformal_rand_reg        ev_dcache_miss;

  (* keep *) wire [31:0] imem_addr;
  (* keep *) wire        dmem_req;
  (* keep *) wire        dmem_we;
  (* keep *) wire [3:0]  dmem_be;
  (* keep *) wire [31:0] dmem_addr;
  (* keep *) wire [31:0] dmem_wdata;
  (* keep *) wire        fence_i;

`ifdef RV_FORMAL_NO_BPRED
  localparam [0:0] BPRED = 1'b0;
`else
  localparam [0:0] BPRED = 1'b1;
`endif

  rv_core #(.BPRED(BPRED)) uut (
    .clk            (clock),
    .rst_n          (!reset),

    .imem_addr      (imem_addr),
    .imem_rdata     (imem_rdata),
    .imem_wait      (imem_wait),

    .dmem_req       (dmem_req),
    .dmem_we        (dmem_we),
    .dmem_be        (dmem_be),
    .dmem_addr      (dmem_addr),
    .dmem_wdata     (dmem_wdata),
    .dmem_rdata     (dmem_rdata),
    .dmem_wait      (dmem_wait),

    .fence_i        (fence_i),
    .ev_icache_miss (ev_icache_miss),
    .ev_dcache_miss (ev_dcache_miss),

    .rvfi_valid     (rvfi_valid),
    .rvfi_order     (rvfi_order),
    .rvfi_insn      (rvfi_insn),
    .rvfi_trap      (rvfi_trap),
    .rvfi_halt      (rvfi_halt),
    .rvfi_intr      (rvfi_intr),
    .rvfi_mode      (rvfi_mode),
    .rvfi_ixl       (rvfi_ixl),
    .rvfi_rs1_addr  (rvfi_rs1_addr),
    .rvfi_rs2_addr  (rvfi_rs2_addr),
    .rvfi_rs1_rdata (rvfi_rs1_rdata),
    .rvfi_rs2_rdata (rvfi_rs2_rdata),
    .rvfi_rd_addr   (rvfi_rd_addr),
    .rvfi_rd_wdata  (rvfi_rd_wdata),
    .rvfi_pc_rdata  (rvfi_pc_rdata),
    .rvfi_pc_wdata  (rvfi_pc_wdata),
    .rvfi_mem_addr  (rvfi_mem_addr),
    .rvfi_mem_rmask (rvfi_mem_rmask),
    .rvfi_mem_wmask (rvfi_mem_wmask),
    .rvfi_mem_rdata (rvfi_mem_rdata),
    .rvfi_mem_wdata (rvfi_mem_wdata)
  );

`ifdef RISCV_FORMAL_BUS
  // Bus channels for riscv-formal's bus checks (bus_imem, bus_dmem), which
  // compare the memory traffic with the retired instructions: every
  // instruction retires with the word memory holds at its PC, and every load
  // reads what the older stores wrote, so no request from an instruction
  // that never retires may reach memory. Within a cycle the channels are in
  // age order: the load committing in MEM is older than the store leaving EX.
  //   0  fetch: the word on imem_rdata, for the address presented the cycle
  //      before, in every cycle without a wait
  //   1  load data: taken in the cycle the load commits (the first cycle
  //      after its request with no wait)
  //   2  store: the request itself (one is only sent when it is accepted)
`define RISCV_FORMAL_CHANNEL_SIGNAL(channels, width, name) \
  (* keep *) reg [(width) - 1:0] ch0_``name; assign rvfi_``name[0 * (width) +: (width)] = ch0_``name;
`RVFI_BUS_SIGNALS
`undef RISCV_FORMAL_CHANNEL_SIGNAL
`define RISCV_FORMAL_CHANNEL_SIGNAL(channels, width, name) \
  (* keep *) reg [(width) - 1:0] ch1_``name; assign rvfi_``name[1 * (width) +: (width)] = ch1_``name;
`RVFI_BUS_SIGNALS
`undef RISCV_FORMAL_CHANNEL_SIGNAL
`define RISCV_FORMAL_CHANNEL_SIGNAL(channels, width, name) \
  (* keep *) reg [(width) - 1:0] ch2_``name; assign rvfi_``name[2 * (width) +: (width)] = ch2_``name;
`RVFI_BUS_SIGNALS
`undef RISCV_FORMAL_CHANNEL_SIGNAL

  wire freeze = imem_wait || dmem_wait;

  reg        started = 1'b0;
  reg [31:0] imem_addr_q;
  always @(posedge clock) begin
    started     <= 1'b1;
    imem_addr_q <= imem_addr;
  end

  reg        ld_pend = 1'b0;
  reg [31:0] ld_addr;
  reg [3:0]  ld_be;
  always @(posedge clock) begin
    if (reset) ld_pend <= 1'b0;
    else begin
      if (ld_pend && !freeze) ld_pend <= 1'b0;
      if (dmem_req && !dmem_we) begin
        ld_pend <= 1'b1;
        ld_addr <= {dmem_addr[31:2], 2'b00};
        ld_be   <= dmem_be;
      end
    end
  end

  always @* begin
    ch0_bus_valid = started && !reset && !imem_wait;
    ch0_bus_insn  = 1'b1;
    ch0_bus_data  = 1'b0;
    ch0_bus_fault = 1'b0;
    ch0_bus_addr  = imem_addr_q;
    ch0_bus_rmask = 4'b1111;
    ch0_bus_wmask = 4'b0000;
    ch0_bus_rdata = imem_rdata;
    ch0_bus_wdata = 32'd0;

    ch1_bus_valid = !reset && ld_pend && !freeze;
    ch1_bus_insn  = 1'b0;
    ch1_bus_data  = 1'b1;
    ch1_bus_fault = 1'b0;
    ch1_bus_addr  = ld_addr;
    ch1_bus_rmask = ld_be;
    ch1_bus_wmask = 4'b0000;
    ch1_bus_rdata = dmem_rdata;
    ch1_bus_wdata = 32'd0;

    ch2_bus_valid = !reset && dmem_req && dmem_we;
    ch2_bus_insn  = 1'b0;
    ch2_bus_data  = 1'b1;
    ch2_bus_fault = 1'b0;
    ch2_bus_addr  = {dmem_addr[31:2], 2'b00};
    ch2_bus_rmask = 4'b0000;
    ch2_bus_wmask = dmem_be;
    ch2_bus_rdata = 32'd0;
    ch2_bus_wdata = dmem_wdata;
  end
`endif

`ifdef RISCV_FORMAL_FAIRNESS
  // The pipeline is frozen while either memory waits. For liveness, a freeze
  // never lasts more than two cycles in a row.
  reg [1:0] frozen = 2'b00;
  always @(posedge clock) frozen <= {frozen[0], imem_wait || dmem_wait};
  always @* assume (!((imem_wait || dmem_wait) && frozen == 2'b11));
`endif
endmodule
