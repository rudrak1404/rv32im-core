# RV32IM core: specification

This document is the contract the RTL and the testbench are checked against.
If the RTL and this document disagree, one of them has a bug.

## 1. ISA

| Item | Choice |
| --- | --- |
| Base | RV32I |
| Extensions | M, Zicsr, Zifencei |
| Privilege | Machine mode only (no U or S mode) |
| Reset PC | 0x8000_0000 (parameter RESET_PC) |
| Interrupts | None. mie is writable, mip reads 0, no interrupt is ever taken |
| Misaligned loads and stores | Trap (cause 4 / 6). No hardware support |
| Compressed instructions | Not supported: any encoding with instr[1:0] != 11 is illegal |
| Debug triggers (Sdtrig) | Not implemented: tselect and tdata* trap as illegal |
| PMP | Not implemented: pmpcfg* and pmpaddr* trap as illegal |

FENCE is a no-op (single in-order hart; the memory system keeps program
order, section 6). FENCE.I refetches the instructions after it and clears the
instruction cache. WFI (exactly 0x10500073) is a no-op.

## 2. Pipeline

Five stages, in order, single issue:

| Stage | Work |
| --- | --- |
| IF | PC register, branch prediction; the instruction memory returns the word one cycle after its address |
| ID | Decode, register file read, hazard check |
| EX | Forwarding, ALU, branch resolution, multiplier stage 1, divider, data memory request |
| MEM | Commit point: load data, multiplier stage 2, CSR access, trap entry, MRET |
| WB | Register write, RVFI retire |

Hazards:

- Forwarding from EX/MEM and MEM/WB into EX. When both hold the register,
  EX/MEM (the newer value) wins.
- The register file is write-first: a read in ID of the register being written
  in WB returns the new value.
- Late results: loads, multiplies and CSR reads produce their value at the end
  of MEM. An instruction that uses one directly behind it stalls 1 cycle.
- Divides hold EX until the divider finishes (34 cycles in EX, see section 4).
- Branches and jumps resolve in EX against the next PC predicted in IF. A
  misprediction costs 2 cycles; a correct prediction costs nothing. FENCE.I
  always redirects to pc + 4.
- While EX waits, its operand registers are refreshed with forwarded values,
  so results that retire during the wait are not lost.
- imem_wait / dmem_wait freeze IF..MEM. WB never stalls (it receives a bubble).

## 3. Exceptions

All exceptions are taken in MEM, so they are precise: every older instruction
has completed and no younger one has changed state (younger stores are killed
in EX, CSR writes happen only in MEM).

| Cause | mcause | mtval | Raised in |
| --- | --- | --- | --- |
| Instruction address misaligned | 0 | target address | EX (taken jump or branch with target[1] set) |
| Illegal instruction | 2 | instruction bits | ID (decode) or MEM (missing CSR, write to read-only CSR) |
| Breakpoint (EBREAK) | 3 | pc of the EBREAK | ID |
| Load address misaligned | 4 | address | EX |
| Store address misaligned | 6 | address | EX |
| Environment call (ECALL) | 11 | 0 | ID |

Trap entry: mepc = pc, mcause, mtval as above, mstatus.MPIE = MIE, MIE = 0,
pc = mtvec base. MRET: MIE = MPIE, MPIE = 1, pc = mepc. A trapped instruction
writes no register and is not counted in minstret.

## 4. Multiply and divide

- Multiply: two-stage pipeline (33x17 partial products in EX, sum in MEM). A
  new multiply can start every cycle. Result latency: available to the
  instruction two behind it without a stall. Operand isolation (week 7): the
  multiplier's inputs are held at zero unless a multiply is in EX, and its
  pipeline register loads only for a multiply, so other instructions'
  operands do not switch its partial-product arrays.
- Divide: radix-2 restoring, fixed latency. After `start`, `busy` is high for
  exactly 32 cycles, then `done` until the pipeline takes the result.
- x / 0 gives quotient all ones and remainder x; -2^31 / -1 gives quotient
  -2^31 and remainder 0. Neither traps.

## 2a. Branch prediction

Parameter BPRED (default 1). Looked up in IF with the fetch PC, updated in EX
by every instruction that leaves EX without an exception.

| Structure | Size | Index / tag | Contents |
| --- | --- | --- | --- |
| BTB | 64 entries, direct mapped | pc[7:2] / pc[31:8] | valid, target[31:2], conditional-branch flag |
| BHT | 256 two-bit counters | pc[9:2] | reset to 01 (weakly not taken) |

- Prediction: a BTB hit on a JAL/JALR entry predicts taken to the stored
  target; a hit on a branch entry predicts taken when its counter is 2 or 3.
  Otherwise pc + 4.
- Update: a conditional branch moves its counter toward the outcome. Any taken
  branch or jump writes its BTB entry. An instruction that is not a branch or
  jump but was predicted taken (stale entry) clears the entry.
- EX compares the real next PC with the predicted one for every instruction,
  so a wrong prediction (including a JALR to a new target) only costs cycles.
  There is no return address stack.
- BPRED = 0 predicts pc + 4 always: every taken branch or jump costs 2 cycles.

## 5. CSRs

| CSR | Address | Behaviour |
| --- | --- | --- |
| mstatus | 0x300 | MIE (bit 3), MPIE (bit 7) writable; MPP reads 11 |
| misa | 0x301 | Read-only 0x4000_1100 (RV32, I, M); writes ignored |
| mie | 0x304 | MSIE, MTIE, MEIE writable |
| mtvec | 0x305 | BASE[31:2] and MODE bit 0 writable; bit 1 reads 0. Exceptions always go to BASE |
| mstatush | 0x310 | Reads 0 |
| mcountinhibit | 0x320 | CY (bit 0) stops mcycle, IR (bit 2) stops minstret; other bits read 0 |
| mscratch | 0x340 | Read/write |
| mepc | 0x341 | Bits [1:0] read 0 |
| mcause, mtval | 0x342, 0x343 | Read/write |
| mip | 0x344 | Reads 0, writes ignored |
| mcycle[h], minstret[h] | 0xB00/B80, 0xB02/B82 | 64-bit counters. A write replaces that cycle's increment and leaves the other half unchanged (as Spike) |
| cycle[h], instret[h] | 0xC00/C80, 0xC02/C82 | Read-only shadows |
| mvendorid, marchid, mimpid, mhartid, mconfigptr | 0xF11-0xF15 | Read 0 |
| mhpmcounter3[h] | 0xB03/B83 | Branch and jump mispredictions (retired instructions only) |
| mhpmcounter4[h] | 0xB04/B84 | Branches and jumps retired |
| mhpmcounter5[h] | 0xB05/B85 | Instruction cache line refills (wrong-path fetches included) |
| mhpmcounter6[h] | 0xB06/B86 | Data cache load refills (uncached loads not counted) |
| mhpmcounter7-31[h] | 0xB07-B1F, 0xB87-B9F | Read 0, writes ignored |
| mhpmevent3-6 | 0x323-0x326 | Read the fixed event id 1-4; writes ignored |
| mhpmevent7-31 | 0x327-0x33F | Read 0, writes ignored |

The performance counters are writable like mcycle. They cannot be inhibited:
mcountinhibit bits 3-31 read 0 (WARL). In the configuration without caches
the cache counters stay 0.

Any other address is an illegal instruction. A write to a read-only address
(addr[11:10] = 11) is an illegal instruction; a read is fine. CSRRS/CSRRC with
rs1 = x0 (or uimm = 0) do not write, so they are legal on read-only CSRs.

## 6. Memory interface

### Core ports (rv_core)

Instruction port: `imem_addr` out, `imem_rdata` in one cycle later,
`imem_wait` in (freeze while high; the core holds `imem_addr` stable). `fence_i`
out pulses when FENCE.I leaves EX.

Data port: request at the end of EX (`dmem_req`, `dmem_we`, `dmem_be[3:0]`,
`dmem_addr`, lane-aligned `dmem_wdata`), read data in during MEM
(`dmem_rdata`, the full word), `dmem_wait` in. A request is only issued when EX
advances and nothing older is trapping, so it is never repeated or cancelled,
and a store that was sent always commits. `dmem_rdata` must hold its value
until the next request. `dmem_wait` must not depend combinationally on
`dmem_req`.

rv_core alone, with tightly coupled memories on these ports, is the
configuration for formal verification.

### Memory system (rv_top)

    rv_core --imem--> rv_icache --\
            --dmem--> rv_dcache ---+--> rv_axi_master --> AXI4-Lite master port

| Block | Choice |
| --- | --- |
| I-cache | Direct mapped, 2 KB (ICACHE_BYTES), 16-byte lines, flip-flop arrays. FENCE.I clears all valid bits |
| D-cache | Direct mapped, 2 KB (DCACHE_BYTES), 16-byte lines, write-through, no allocation on a store miss, 4-entry write buffer (WB_DEPTH, a power of 2) |
| Refill | 4 single-word reads, word 0 first; the word is delivered on the cycle after the line is written |
| Cacheable | Addresses with bit 31 set (0x8000_0000 and up). Other loads are single uncached reads; every store is a single write |
| Bus | AXI4-Lite, 32-bit, one read and one write outstanding. The D-cache wins when both caches miss together |
| Ordering | No read starts while the write buffer holds a store, so refills, uncached loads and the I-cache refill after FENCE.I see every older store |
| Bus errors | RRESP/BRESP are ignored (no access-fault exceptions): a read of a hole returns the slave's data |
| AxPROT | 001 (privileged data); ARPROT 101 for instruction fetches |

Timing with the testbench's zero-wait slave: a hit costs nothing; each refill
word takes 4 bus cycles, so a refill stalls about 17 cycles; a store stalls
only when the write buffer is full. A store can leave the write buffer before
it retires (when MEM is held for another reason); this is safe because MEM is
the commit point and nothing can cancel it there.

## 7. RVFI

The retire port follows the RISC-V Formal Interface with the aligned-memory
convention (define RISCV_FORMAL_ALIGNED_MEM for riscv-formal): `rvfi_mem_addr`
is word aligned, masks select byte lanes, data is lane-aligned. Unused source
registers report address 0 and data 0. A trapped instruction retires with
`rvfi_trap = 1`, `rd_addr = 0`, empty masks and `pc_wdata` = trap vector. The
first instruction after a trap has `rvfi_intr = 1`. The port has no CSR
signals (rvfi_csr_*) yet.

Formal-only code in the RTL, compiled only by make formal and make sva (no
effect on simulation or synthesis):

| Define | File | Effect |
| --- | --- | --- |
| RISCV_FORMAL_ALTOPS | rv_mul.sv, rv_div.sv | results replaced by riscv-formal's stand-in formulas; the divider runs 4 iterations |
| RV_FORMAL_FREE_PRED | rv_bpred.sv | the prediction is a free input every cycle |
| RV_DCACHE_FORMAL | rv_dcache.sv | data-integrity model for one symbolic address, and the helper invariants for the induction |
| RV_ICACHE_FORMAL | rv_icache.sv | FENCE.I model for one symbolic address, and the helper invariants |

## 8. Reference model and known differences

Spike (commit 7df94dc) is configured to match this spec:
`--isa=rv32im_zicsr_zifencei_zicntr --priv=m --pmpregions=0 --triggers=0
--wfi-as-nop -m0x80000000:0x10000000`. What still differs, all by design:

| Item | Spike | This core | Handled by |
| --- | --- | --- | --- |
| tselect | Exists even with --triggers=0 | Illegal (no Sdtrig) | rv32mi-p-breakpoint is a known difference in lockstep and a skip in make isa |
| mvendorid, marchid, mimpid | Spike's IDs (marchid = 5) | 0 | Lockstep masks reads of 0xF11-0xF13 |
| Absolute mcycle/minstret | Spike's boot ROM runs 5 instructions before 0x80000000 | Count from reset at 0x80000000 | Lockstep masks counter reads; directed tests check differences |
| mip.MTIP | The CLINT timer can set it | mip reads 0 | The random generator does not read mip |
| mhpmcounter3-31, mhpmevent3-31 | Read 0 | Count mispredictions and cache misses (section 5) | Lockstep masks their reads; tests/hw/hpm.S checks them |

## 9. Low power and what is not built

Week 7's low-power changes are in docs/low_power.md: operand isolation in
the multiplier (section 4) is in the RTL; clock gating is inferred in
synthesis for the layout only (the RTL keeps enable flip-flops, so every
simulation and proof sees the same design). Fetch needed no change: the
I-cache registers the fetch address and the core holds it during a stall.

Possible later: a return address stack, a gshare predictor,
critical-word-first refills, interrupts (the SoC's copy of the core in the
soc branch adds machine timer and external interrupts).
