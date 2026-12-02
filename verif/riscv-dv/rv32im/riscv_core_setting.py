"""riscv-dv (pygen) core setting for this core: RV32IM + Zicsr + Zifencei,
machine mode only (docs/spec.md).

pygen imports the setting as pygen_src.target.<target>.riscv_core_setting,
so scripts/riscvdv_gen.py copies this file into the riscv-dv install
(~/riscv-tools/riscv-dv/pygen/pygen_src/target/rv32im/) before generating.
Based on riscv-dv's rv32i setting; the differences are marked.
"""
import math
from pygen_src.riscv_instr_pkg import (privileged_reg_t, satp_mode_t,
                                       riscv_instr_group_t, mtvec_mode_t,
                                       privileged_mode_t)

XLEN = 32
SATP_MODE = satp_mode_t.BARE
supported_privileged_mode = [privileged_mode_t.MACHINE_MODE]
unsupported_instr = []
# this core: I and M
supported_isa = [riscv_instr_group_t.RV32I, riscv_instr_group_t.RV32M]
# this core takes no interrupts, and exceptions always go to the mtvec base
supported_interrupt_mode = [mtvec_mode_t.DIRECT]
max_interrupt_vector_num = 16
support_pmp = 0
support_debug_mode = 0
support_umode_trap = 0
support_sfence = 0
# this core: misaligned loads and stores trap (no hardware support)
support_unaligned_load_store = 0
NUM_FLOAT_GPR = 32
NUM_GPR = 32
NUM_VEC_GPR = 32
VECTOR_EXTENSION_ENABLE = 0
VLEN = 512
ELEN = 32
SELEN = 8
VELEN = int(math.log(ELEN) // math.log(2)) - 3
MAX_LMUL = 8
NUM_HARTS = 1

# this core has no mcounteren (an access is an illegal instruction)
implemented_csr = [privileged_reg_t.MVENDORID,
                   privileged_reg_t.MARCHID,
                   privileged_reg_t.MIMPID,
                   privileged_reg_t.MHARTID,
                   privileged_reg_t.MSTATUS,
                   privileged_reg_t.MISA,
                   privileged_reg_t.MIE,
                   privileged_reg_t.MTVEC,
                   privileged_reg_t.MSCRATCH,
                   privileged_reg_t.MEPC,
                   privileged_reg_t.MCAUSE,
                   privileged_reg_t.MTVAL,
                   privileged_reg_t.MIP
                   ]
custom_csr = []
