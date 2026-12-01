#!/usr/bin/env python3
"""Negative controls: break the RTL on purpose and check that the tests fail.

Each mutant is one hand-written edit to a hazard, forwarding, trap, cache,
bus or branch-prediction path. For every mutant the RTL is copied, edited,
rebuilt with Verilator, and run on the directed tests, the hw tests and
riscv-tests. A mutant is "killed" when at least one test fails. Every mutant
here is a functional bug, so every one must be killed. (A predictor bug that
only costs cycles is not a functional bug: the EX check repairs every wrong
prediction.)

Usage: negative_controls.py --build <dir> --report <file>
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MUTANTS = [
    ("no_load_use_stall", "rv_core.sv",
     "  assign load_use = d_valid && e_valid && e_ctrl.rd_we && e_late &&",
     "  assign load_use = 1'b0 && d_valid && e_valid && e_ctrl.rd_we && e_late &&"),
    ("fwd_priority_swapped", "rv_core.sv",
     "    if (m_hit)      return m_val;\n    if (w_hit)      return w_val;",
     "    if (w_hit)      return w_val;\n    if (m_hit)      return m_val;"),
    ("no_operand_refresh_in_hold", "rv_core.sv",
     "      e_rs1_val <= e_rs1_fwd;\n      e_rs2_val <= e_rs2_fwd;",
     "      e_rs1_val <= e_rs1_val;\n      e_rs2_val <= e_rs2_val;"),
    ("store_not_killed_by_trap", "rv_core.sv",
     "  assign dmem_req   = e_valid && e_mem_op && !e_exc && !hold_e && !redirect_m;",
     "  assign dmem_req   = e_valid && e_mem_op && !e_exc && !hold_e;"),
    ("branch_shadow_not_flushed", "rv_core.sv",
     "    end else if (redirect_m || redirect_e) begin\n      e_valid <= 1'b0;",
     "    end else if (redirect_m) begin\n      e_valid <= 1'b0;"),
    ("no_regfile_bypass", "rv_regfile.sv",
     "    else if (we && waddr == raddr1)      rdata1 = wdata;\n",
     ""),
    ("mul_not_late", "rv_core.sv",
     "  assign e_late = (e_ctrl.wb_sel == WB_MEM) || (e_ctrl.wb_sel == WB_MUL) ||",
     "  assign e_late = (e_ctrl.wb_sel == WB_MEM) ||"),
    ("div_by_zero_sign", "rv_div.sv",
     "          neg_q    <= is_signed && (a[31] ^ b[31]) && (b != 32'd0);",
     "          neg_q    <= is_signed && (a[31] ^ b[31]);"),
    ("mepc_off_by_4", "rv_csr.sv",
     "        mepc_q       <= trap_pc;",
     "        mepc_q       <= trap_pc + 30'd1;"),
    ("x0_write_enabled", "rv_decoder.sv",
     "    if (rd == 5'd0) ctrl.rd_we = 1'b0;\n",
     ""),
    # Week 3: branch prediction, caches, bus interface
    ("mispredict_checked_against_pc4", "rv_core.sv",
     "  assign e_mispredict   = (e_next_pc != e_pred_npc);",
     "  assign e_mispredict   = (e_next_pc != e_pc4);"),
    ("dcache_store_hit_not_written", "../mem/rv_dcache.sv",
     "    end else if (st_go && cacheable && hit) begin",
     "    end else if (1'b0) begin"),
    ("dcache_tag_ignored", "../mem/rv_dcache.sv",
     "  assign hit       = valid[idx] && (tags[idx] == p_addr[31 -: TW]);",
     "  assign hit       = valid[idx];"),
    ("dcache_fill_words_swapped", "../mem/rv_dcache.sv",
     "      data[idx] <= {rd_data, fill_buf[2], fill_buf[1], fill_buf[0]};",
     "      data[idx] <= {rd_data, fill_buf[2], fill_buf[0], fill_buf[1]};"),
    ("write_buffer_overflow", "../mem/rv_dcache.sv",
     "  assign st_go     = idle && p_valid &&  p_we && !wb_full;\n"
     "  assign st_block  = idle && p_valid &&  p_we &&  wb_full;",
     "  assign st_go     = idle && p_valid &&  p_we;\n"
     "  assign st_block  = 1'b0;"),
    ("icache_tag_ignored", "../mem/rv_icache.sv",
     "  assign hit       = valid[idx] && (tags[idx] == req_addr[31 -: TW]);",
     "  assign hit       = valid[idx];"),
    ("icache_not_flushed_by_fence_i", "../mem/rv_icache.sv",
     "      if (flush) valid <= '0;",
     "      if (1'b0) valid <= '0;"),
    ("read_overtakes_write_buffer", "../mem/rv_axi_master.sv",
     "  assign reads_allowed = (ws == W_IDLE) && !wr_req;",
     "  assign reads_allowed = 1'b1;"),
]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--gparam", action="append", default=[],
                    help="tb_top parameter, e.g. CACHED=1 (passed to Verilator as -G)")
    ap.add_argument("--simarg", action="append", default=[],
                    help="extra simulator argument, e.g. +axi_stall=30")
    a = ap.parse_args()

    # The tests that fail on the unmodified core by design are left out, so a
    # failure always means the mutant was detected.
    by_design = {"rv32ui-p-ma_data", "rv32mi-p-pmpaddr", "rv32mi-p-breakpoint"}
    elfs = sorted(e for e in glob.glob(os.path.join(a.build, "directed", "*.elf")) +
                  glob.glob(os.path.join(a.build, "hw", "*.elf")) +
                  glob.glob(os.path.join(a.build, "isa", "*.elf"))
                  if os.path.splitext(os.path.basename(e))[0] not in by_design)
    if not elfs:
        print("build the directed and isa tests first (make directed isa)")
        return 2
    files = open(os.path.join(ROOT, "rtl/core/files.f")).read().split()

    rows, survived, errors = [], 0, 0
    for name, fname, old, new in MUTANTS:
        work = os.path.join(a.build, "negctl", name)
        shutil.rmtree(work, ignore_errors=True)
        for f in files:
            os.makedirs(os.path.dirname(os.path.join(work, f)), exist_ok=True)
            shutil.copy(os.path.join(ROOT, f), os.path.join(work, f))
        path = os.path.normpath(os.path.join(work, "rtl/core", fname))
        src = open(path).read()
        if src.count(old) != 1:
            print(f"{name}: edit does not apply")
            return 2
        open(path, "w").write(src.replace(old, new))

        rtl = [os.path.join(work, f) for f in files]
        build = subprocess.run(
            ["verilator", "--binary", "-O2", "-j", "0", "--timing", "-Wno-fatal",
             "--top-module", "tb_top", *[f"-G{g}" for g in a.gparam],
             "-Mdir", os.path.join(work, "obj"), *rtl,
             os.path.join(ROOT, "tb/tb_top.sv"), "-o", "Vtb_top"],
            capture_output=True, text=True)
        if build.returncode != 0:
            print(build.stdout[-2000:] + build.stderr[-2000:])
            rows.append((name, "ERROR", "mutant did not build"))
            errors += 1
            print(f"{name}: {rows[-1][1]} {rows[-1][2]}", flush=True)
            continue
        run = subprocess.run(
            [sys.executable, os.path.join(ROOT, "scripts/run_tests.py"),
             "--sim", os.path.join(work, "obj/Vtb_top"),
             *[x for arg in a.simarg for x in ("--simarg", arg)],
             "--work", os.path.join(work, "run"), *elfs],
            capture_output=True, text=True)
        failed = [l.split()[0] for l in run.stdout.splitlines()
                  if len(l.split()) > 1 and l.split()[1] in ("FAIL", "TIMEOUT", "ERROR")]
        if failed:
            rows.append((name, "KILLED", f"{len(failed)} tests, e.g. {', '.join(failed[:3])}"))
        else:
            rows.append((name, "SURVIVED", ""))
            survived += 1
        print(f"{name}: {rows[-1][1]} {rows[-1][2]}", flush=True)

    lines = [f"{'mutant':<28} {'result':<9} detail"]
    lines += [f"{n:<28} {r:<9} {d}" for n, r, d in rows]
    killed = sum(1 for r in rows if r[1] == "KILLED")
    lines.append(f"\n{killed} of {len(rows)} mutants killed, {survived} survived, {errors} errors")
    open(a.report, "w", newline="\n").write("\n".join(lines) + "\n")
    print("\n".join(lines))
    return 1 if (survived or errors) else 0


if __name__ == "__main__":
    sys.exit(main())
