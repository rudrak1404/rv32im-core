# RV32IM pipelined core - build and test entry points.
#
#   make lint        Verilator lint, all warnings (must be clean)
#   make unit        block-level testbenches (ALU, MUL, DIV, register file)
#   make isa         riscv-tests rv32ui / rv32um / rv32mi on the full core
#   make directed    directed hazard tests (tests/directed/*.S)
#   make hw          tests of this core's own features (tests/hw/*.S: performance
#                    counters, uncached accesses); not run on Spike
#   make negctl      negative controls: injected bugs must be caught
#   make lockstep    directed + riscv-tests compared with Spike per instruction
#   make random      SEEDS random programs compared with Spike (default 1000)
#   make compliance  riscv-arch-test through RISCOF, signatures compared with Spike
#   make perf        tests/perf/*.S in the four CACHED x BPRED configurations
#   make coremark    EEMBC CoreMark (not a certified score), results checked
#   make gl-coremark the same on the gate-level netlist
#   make gl-power    power from CoreMark's switching activity (routed netlist)
#   make formal      riscv-formal checks on the core (SymbiYosys)
#   make sva         proofs of the AXI master and D-cache properties
#   make riscvdv     riscv-dv (pygen) programs, validated on Spike
#   make uvm         pyuvm testbench: Spike scoreboard + functional coverage
#   make mutation    scripted mutation campaign (MUTANTS single-operator bugs)
#   make equiv       equivalence miters against ultraembedded's riscv_core
#   make synth-smoke sv2v + Yosys generic synthesis: cell count only
#   make pnr         place and route with OpenROAD-flow-scripts (Docker)
#   make gl          gate-level simulation of the routed netlist
#   make all         lint + unit + isa + directed + hw + coremark, then the
#                    headline numbers of every report in results/
#   make summary     only the headline numbers (scripts/summary.py)
#
# Configuration (make <target> VAR=value):
#   CACHED=1          core + I-cache + D-cache + AXI4-Lite master (default);
#                     CACHED=0 is the core alone with tightly coupled memories
#   BPRED=1           branch predictor on (default); BPRED=0 predicts PC + 4
#   ICACHE=2048       instruction / data cache size in bytes (CACHED=1);
#   DCACHE=2048       e.g. 64 for 4-line caches that evict all the time
#   SIMARGS=...       extra simulator plusargs, e.g. SIMARGS=+axi_stall=30
#   RESULTS=results   directory for the reports

SHELL := /bin/bash

# Build outputs stay out of OneDrive when the repo lives on a Windows drive.
ifneq ($(findstring /mnt/,$(shell pwd -P)),)
BUILD ?= $(HOME)/rv32im_build
else
BUILD ?= build
endif

RTL_FILES := $(shell cat rtl/core/files.f)
VERILATOR ?= verilator
VFLAGS    := -Wall -Wno-DECLFILENAME --assert -O2 -j 0
TB_VFLAGS := $(VFLAGS) -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-BLKSEQ -Wno-INITIALDLY \
             -Wno-TIMESCALEMOD -Wno-SYNCASYNCNET --timing

RISCV_PREFIX ?= riscv64-unknown-elf-
RISCV_CC     := $(RISCV_PREFIX)gcc
RISCV_CFLAGS := -march=rv32im_zicsr_zifencei -mabi=ilp32 -static -mcmodel=medany \
                -fvisibility=hidden -nostdlib -nostartfiles

RT     := third_party/riscv-tests
RT_ENV := -I$(RT)/env/p -I$(RT)/isa/macros/scalar -T$(RT)/env/p/link.ld

PY := python3

.PHONY: all lint unit sim isa directed hw perf coremark negctl check-spike lockstep random compliance formal sva \
        check-venv riscvdv uvm mutation equiv synth-smoke pnr gl gl-coremark gl-power gl-compliance clean \
        summary

# CoreMark needs scripts/fetch_deps.sh to have fetched it (as do the tests).
all: lint unit isa directed hw coremark
	@$(PY) scripts/summary.py --results $(RESULTS)

summary:
	@$(PY) scripts/summary.py --results $(RESULTS)

# ----------------------------------------------------------------------------
lint:
	$(VERILATOR) --lint-only $(VFLAGS) --top-module rv_core $(RTL_FILES)
	$(VERILATOR) --lint-only $(VFLAGS) --top-module rv_core -GBPRED=0 $(RTL_FILES)
	$(VERILATOR) --lint-only $(VFLAGS) --top-module rv_top $(RTL_FILES)
	@echo "lint: clean"

# ----------------------------------------------------------------------------
# Unit testbenches: each tb/unit/tb_<name>.sv is a self-checking top level.
UNIT_TBS := $(basename $(notdir $(wildcard tb/unit/tb_*.sv)))

unit: $(addprefix $(BUILD)/unit/,$(addsuffix .pass,$(UNIT_TBS)))
	@echo "unit: all passed ($(UNIT_TBS))"

$(BUILD)/unit/%.pass: tb/unit/%.sv $(RTL_FILES)
	@mkdir -p $(BUILD)/unit/$*
	$(VERILATOR) --binary $(TB_VFLAGS) --top-module $* -Mdir $(BUILD)/unit/$* \
	  $(RTL_FILES) $< -o V$* > $(BUILD)/unit/$*.build.log 2>&1 \
	  || (cat $(BUILD)/unit/$*.build.log; exit 1)
	$(BUILD)/unit/$*/V$* | tee $(BUILD)/unit/$*.log
	@grep -q "^UNIT PASS" $(BUILD)/unit/$*.log && touch $@

# ----------------------------------------------------------------------------
# System simulator, one build per configuration
CACHED  ?= 1
BPRED   ?= 1
ICACHE  ?= 2048
DCACHE  ?= 2048
SIMARGS ?=
RESULTS ?= results
SIM_DIR := $(BUILD)/sim-c$(CACHED)b$(BPRED)i$(ICACHE)d$(DCACHE)
SIM_G   := -GCACHED=$(CACHED) -GBPRED=$(BPRED) -GICACHE_BYTES=$(ICACHE) -GDCACHE_BYTES=$(DCACHE)
SIM     := $(SIM_DIR)/Vtb_top
SIM_OPTS := $(foreach a,$(SIMARGS),--simarg $(a))

$(SIM): tb/tb_top.sv $(RTL_FILES)
	@mkdir -p $(SIM_DIR)
	$(VERILATOR) --binary $(TB_VFLAGS) --top-module tb_top $(SIM_G) \
	  -Mdir $(SIM_DIR) $(RTL_FILES) tb/tb_top.sv -o Vtb_top > $(SIM_DIR)/build.log 2>&1 \
	  || (cat $(SIM_DIR)/build.log; exit 1)

sim: $(SIM)

# ----------------------------------------------------------------------------
# riscv-tests (self-checking ISA tests)
RV32UI := $(basename $(notdir $(wildcard $(RT)/isa/rv32ui/*.S)))
RV32UM := $(basename $(notdir $(wildcard $(RT)/isa/rv32um/*.S)))
RV32MI := $(basename $(notdir $(wildcard $(RT)/isa/rv32mi/*.S)))

ISA_ELFS := $(addprefix $(BUILD)/isa/rv32ui-p-,$(addsuffix .elf,$(RV32UI))) \
            $(addprefix $(BUILD)/isa/rv32um-p-,$(addsuffix .elf,$(RV32UM))) \
            $(addprefix $(BUILD)/isa/rv32mi-p-,$(addsuffix .elf,$(RV32MI)))

# Tests that cannot pass on this core by design (run, but not counted).
ISA_SKIPS := \
  --skip "rv32ui-p-ma_data=misaligned loads/stores trap by design (spec: no hardware misaligned access)" \
  --skip "rv32mi-p-pmpaddr=no PMP (spec: machine mode only, no PMP)" \
  --skip "rv32mi-p-breakpoint=assumes the Sdtrig CSRs exist; this core has no triggers, so tselect traps as illegal"

$(BUILD)/isa/rv32ui-p-%.elf: $(RT)/isa/rv32ui/%.S
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) -I$(RT)/isa/rv64ui $< -o $@

$(BUILD)/isa/rv32um-p-%.elf: $(RT)/isa/rv32um/%.S
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) -I$(RT)/isa/rv64um $< -o $@

$(BUILD)/isa/rv32mi-p-%.elf: $(RT)/isa/rv32mi/%.S
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) -I$(RT)/isa/rv64mi $< -o $@

isa: $(SIM) $(ISA_ELFS)
	@mkdir -p $(RESULTS)
	$(PY) scripts/run_tests.py --sim $(SIM) --work $(BUILD)/isa/run $(SIM_OPTS) \
	  --report $(RESULTS)/isa_report.txt $(ISA_SKIPS) $(ISA_ELFS)

# ----------------------------------------------------------------------------
# Directed hazard tests
DIRECTED_SRCS := $(wildcard tests/directed/*.S)
DIRECTED_ELFS := $(patsubst tests/directed/%.S,$(BUILD)/directed/%.elf,$(DIRECTED_SRCS))

$(BUILD)/directed/%.elf: tests/directed/%.S tests/directed/hazard.h
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) -Itests/directed $< -o $@

directed: $(SIM) $(DIRECTED_ELFS)
	@mkdir -p $(RESULTS)
	$(PY) scripts/run_tests.py --sim $(SIM) --work $(BUILD)/directed/run $(SIM_OPTS) \
	  --report $(RESULTS)/directed_report.txt $(DIRECTED_ELFS)

# ----------------------------------------------------------------------------
# Tests of features Spike does not model (performance counters, the scratch
# register of the testbench), so they are not part of lockstep
HW_SRCS := $(wildcard tests/hw/*.S)
HW_ELFS := $(patsubst tests/hw/%.S,$(BUILD)/hw/%.elf,$(HW_SRCS))

$(BUILD)/hw/%.elf: tests/hw/%.S tests/directed/hazard.h
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) -Itests/directed $< -o $@

hw: $(SIM) $(HW_ELFS)
	@mkdir -p $(RESULTS)
	$(PY) scripts/run_tests.py --sim $(SIM) --work $(BUILD)/hw/run $(SIM_OPTS) \
	  --report $(RESULTS)/hw_report.txt $(HW_ELFS)

# ----------------------------------------------------------------------------
# Performance: cycles and CPI of tests/perf/*.S with and without caches and
# the branch predictor (each configuration is its own simulator build)
PERF_SRCS := $(wildcard tests/perf/*.S)
PERF_ELFS := $(patsubst tests/perf/%.S,$(BUILD)/perf/%.elf,$(PERF_SRCS))

$(BUILD)/perf/%.elf: tests/perf/%.S
	@mkdir -p $(dir $@)
	$(RISCV_CC) $(RISCV_CFLAGS) $(RT_ENV) $< -o $@

perf: $(PERF_ELFS)
	@mkdir -p $(RESULTS)
	@: > $(RESULTS)/perf_report.txt
	@for cfg in 0,0 0,1 1,0 1,1; do c=$${cfg%,*}; b=$${cfg#*,}; \
	  $(MAKE) --no-print-directory sim CACHED=$$c BPRED=$$b > /dev/null || exit 1; \
	  echo "CACHED=$$c BPRED=$$b" >> $(RESULTS)/perf_report.txt; \
	  $(PY) scripts/run_tests.py --sim $(BUILD)/sim-c$${c}b$${b}i$(ICACHE)d$(DCACHE)/Vtb_top \
	    --work $(BUILD)/perf/run $(PERF_ELFS) | grep -v "passed," >> $(RESULTS)/perf_report.txt || exit 1; \
	done
	@cat $(RESULTS)/perf_report.txt

# ----------------------------------------------------------------------------
# CoreMark (EEMBC, third_party/coremark from scripts/fetch_deps.sh) with the
# port in tests/coremark: the 2K performance run, CM_ITER iterations, checked
# against CoreMark's reference CRCs by scripts/coremark_run.py. Not a
# certified score (a simulation runs far shorter than the 10 s CoreMark asks).
CM_DIR   := third_party/coremark
CM_ITER  ?= 10
CM_OPT   ?= -O2
CM_SRCS  := tests/coremark/crt.S tests/coremark/core_portme.c \
            $(addprefix $(CM_DIR)/,core_list_join.c core_main.c core_matrix.c core_state.c core_util.c)
CM_ELF   := $(BUILD)/coremark/coremark-i$(CM_ITER).elf
CM_CC     = $(RISCV_CC) -march=rv32im_zicsr -mabi=ilp32 -static -mcmodel=medany -nostdlib \
            -nostartfiles -ffreestanding $(CM_OPT) '-DFLAGS_STR="$(CM_OPT)"' \
            -Itests/coremark -I$(CM_DIR) -Ttests/coremark/link.ld -Wl,--no-warn-rwx-segments
CM_DEPS  := $(CM_SRCS) tests/coremark/core_portme.h tests/coremark/link.ld

$(CM_ELF): $(CM_DEPS)
	@test -f $(CM_DIR)/core_main.c || { echo "CoreMark not found: run scripts/fetch_deps.sh"; exit 1; }
	@mkdir -p $(dir $@)
	$(CM_CC) -DITERATIONS=$(CM_ITER) $(CM_SRCS) -lgcc -o $@

coremark: $(SIM) $(CM_ELF)
	$(PY) scripts/coremark_run.py --sim $(SIM) --elf $(CM_ELF) --work $(BUILD)/coremark/run $(SIM_OPTS) \
	  --label "RTL, I-cache $(ICACHE) B, D-cache $(DCACHE) B, BPRED=$(BPRED)" \
	  --report $(RESULTS)/coremark_report.txt

# ----------------------------------------------------------------------------
# Lockstep with Spike (installed by scripts/install_tools.sh into ~/riscv-tools)
SPIKE ?= $(HOME)/riscv-tools/spike/bin/spike
SEEDS ?= 1000
FIRST_SEED ?= 1

check-spike:
	@test -x $(SPIKE) || { echo "Spike not found at $(SPIKE): run scripts/install_tools.sh"; exit 1; }

# The directed tests and riscv-tests, run on both and compared per instruction.
# Known differences are spec choices, not bugs (docs/spec.md).
LOCKSTEP_KNOWN := \
  --known "rv32mi-p-breakpoint=Spike keeps tselect even with --triggers=0; this core has no Sdtrig CSRs"

lockstep: check-spike $(SIM) $(DIRECTED_ELFS) $(ISA_ELFS)
	@mkdir -p $(RESULTS)
	SPIKE=$(SPIKE) $(PY) scripts/lockstep.py --sim $(SIM) --work $(BUILD)/lockstep $(SIM_OPTS) \
	  --report $(RESULTS)/lockstep_tests.txt $(LOCKSTEP_KNOWN) --elf $(DIRECTED_ELFS) $(ISA_ELFS)

# SEEDS constrained-random programs (scripts/gen_random.py), compared with Spike
random: check-spike $(SIM)
	@mkdir -p $(RESULTS)
	SPIKE=$(SPIKE) $(PY) scripts/lockstep.py --sim $(SIM) --work $(BUILD)/random $(SIM_OPTS) \
	  --report $(RESULTS)/random_report.txt --random $(SEEDS) --first-seed $(FIRST_SEED)

# ----------------------------------------------------------------------------
# Official compliance: riscv-arch-test through RISCOF, signatures compared
# with Spike configured like the core. The plugins are staged in the build
# directory because RISCOF builds shell commands from their paths.
ARCH_TEST ?= $(HOME)/riscv-tools/riscv-arch-test
RISCOF    ?= $(HOME)/riscv-tools/riscof-venv/bin/riscof
RF_WORK   := $(BUILD)/riscof

compliance: check-spike $(SIM)
	@test -x $(RISCOF) || { echo "RISCOF not found at $(RISCOF): run scripts/install_tools.sh"; exit 1; }
	rm -rf $(RF_WORK) && mkdir -p $(RF_WORK)
	cp -r verif/riscof/rv32im_core verif/riscof/spike_ref $(RF_WORK)/
	cp scripts/elf2hex.py $(RF_WORK)/rv32im_core/
	printf '%s\n' '[RISCOF]' 'ReferencePlugin=spike_ref' 'ReferencePluginPath=$(RF_WORK)/spike_ref' \
	  'DUTPlugin=rv32im_core' 'DUTPluginPath=$(RF_WORK)/rv32im_core' '' \
	  '[rv32im_core]' 'pluginpath=$(RF_WORK)/rv32im_core' \
	  'ispec=$(RF_WORK)/rv32im_core/rv32im_core_isa.yaml' \
	  'pspec=$(RF_WORK)/rv32im_core/rv32im_core_platform.yaml' 'sim=$(SIM) $(SIMARGS)' 'jobs=16' '' \
	  '[spike_ref]' 'pluginpath=$(RF_WORK)/spike_ref' 'spike=$(SPIKE)' \
	  'env=$(RF_WORK)/rv32im_core/env' 'jobs=16' > $(RF_WORK)/config.ini
	cd $(RF_WORK) && $(RISCOF) run --config=config.ini --suite=$(ARCH_TEST)/riscv-test-suite/ \
	  --env=$(ARCH_TEST)/riscv-test-suite/env --work-dir=$(RF_WORK)/work --no-browser \
	  > $(RF_WORK)/riscof.log 2>&1 || true
	@mkdir -p $(RESULTS)
	$(PY) scripts/riscof_summary.py $(RF_WORK)/riscof.log $(RESULTS)/compliance_report.txt

# ----------------------------------------------------------------------------
# Negative controls: hand-made hazard bugs that the tests must catch
negctl: isa directed hw
	$(PY) scripts/negative_controls.py --build $(BUILD) --report $(RESULTS)/negative_controls.txt \
	  --gparam CACHED=$(CACHED) --gparam BPRED=$(BPRED) \
	  --gparam ICACHE_BYTES=$(ICACHE) --gparam DCACHE_BYTES=$(DCACHE) $(SIM_OPTS)

# ----------------------------------------------------------------------------
# riscv-formal on rv_core, the core alone (SymbiYosys, yices and riscv-formal
# come from scripts/install_tools.sh). The RTL is converted with sv2v:
#   RISCV_FORMAL_ALTOPS   multiply/divide results replaced by riscv-formal's
#                         stand-in formulas, divider shortened to 4 iterations
#   RV_FORMAL_FREE_PRED   the solver picks the branch prediction every cycle
# verif/formal/checks.cfg lists the checks and depths. FORMAL_CHECKS="..."
# runs only the named ones (e.g. "insn_add_ch0 cover"); FORMAL_TIMEOUT=600
# stops each check after 600 s; BPRED=0 proves the build without a
# predictor. The report is results/formal_report.txt.
RVFORMAL     ?= $(HOME)/riscv-tools/riscv-formal
FORMAL_BIN   ?= $(HOME)/riscv-tools/formal/bin
FORMAL_DIR   := $(BUILD)/formal
FORMAL_JOBS  ?= 8
FORMAL_CHECKS ?=
FORMAL_TIMEOUT ?=
FORMAL_CFG   ?= verif/formal/checks.cfg
FORMAL_DEFS  := -DRISCV_FORMAL_ALTOPS -DRV_FORMAL_FREE_PRED
# FORMAL_RTL: where the RTL is read from (scripts/formal_mutants.py points it
# at a copy with one bug in it)
FORMAL_RTL   ?= rtl
CORE_FILES   := $(patsubst rtl/%,$(FORMAL_RTL)/%,$(filter rtl/core/%,$(RTL_FILES)))

formal:
	@test -f $(RVFORMAL)/checks/genchecks.py || { echo "riscv-formal not found at $(RVFORMAL): run scripts/install_tools.sh"; exit 1; }
	@test -x $(FORMAL_BIN)/sby || { echo "SymbiYosys not found in $(FORMAL_BIN): run scripts/install_tools.sh"; exit 1; }
	rm -rf $(FORMAL_DIR) && mkdir -p $(FORMAL_DIR)/cores/rv32im
	ln -s $(RVFORMAL)/checks $(FORMAL_DIR)/checks
	ln -s $(RVFORMAL)/insns $(FORMAL_DIR)/insns
	# the real register file and ALU are left out when riscv-formal asks for
	# the blackbox ones (verif/formal/regfile_blackbox.v, alu_blackbox.v)
	sv2v $(FORMAL_DEFS) $(CORE_FILES) | awk \
	  '/^module rv_regfile/ { print "`ifndef RISCV_FORMAL_BLACKBOX_REGS"; wrap = 1 } \
	   /^module rv_alu/     { print "`ifndef RISCV_FORMAL_BLACKBOX_ALU"; wrap = 1 } \
	   { print } \
	   /^endmodule/ && wrap { print "`endif"; wrap = 0 }' > $(FORMAL_DIR)/cores/rv32im/rv32im.v
	cat verif/formal/regfile_blackbox.v verif/formal/alu_blackbox.v >> $(FORMAL_DIR)/cores/rv32im/rv32im.v
	{ if [ "$(BPRED)" = 0 ]; then echo '`define RV_FORMAL_NO_BPRED'; fi; cat verif/formal/wrapper.sv; } \
	  > $(FORMAL_DIR)/cores/rv32im/wrapper.sv
	cp $(FORMAL_CFG) $(FORMAL_DIR)/cores/rv32im/checks.cfg
	cd $(FORMAL_DIR)/cores/rv32im && $(PY) ../../checks/genchecks.py > genchecks.log
	sed -i 's/^abc bmc3$$/smtbmc yices/' $(FORMAL_DIR)/cores/rv32im/checks/cover.sby
	# ABC rejects the smtbmc-only "skip" option (it only saves time there:
	# the assertions are enabled in the check cycle alone anyway)
	sed -i '/^skip [0-9]*$$/d' $(FORMAL_DIR)/cores/rv32im/checks/*.sby
	if [ -n "$(FORMAL_TIMEOUT)" ]; then \
	  sed -i '/^\[options\]$$/a timeout $(FORMAL_TIMEOUT)' $(FORMAL_DIR)/cores/rv32im/checks/*.sby; fi
	PATH=$(FORMAL_BIN):$$PATH $(MAKE) -C $(FORMAL_DIR)/cores/rv32im/checks -k -j$(FORMAL_JOBS) \
	  $(FORMAL_CHECKS) > $(FORMAL_DIR)/run.log 2>&1 || true
	@mkdir -p $(RESULTS)
	$(PY) scripts/formal_summary.py $(FORMAL_DIR)/cores/rv32im/checks $(RESULTS)/formal_report.txt

# ----------------------------------------------------------------------------
# Proofs of the memory system's own properties (verif/formal/sva):
#   axi_master  the AXI4-Lite rules, the store/read ordering, progress
#   dcache      every load returns its program-order value
#   icache      the FENCE.I contract
# Tasks in the .sby files: safety (unbounded), full (the 2 KB caches), live
# (AXI progress), cover (the situations proved about are reachable), bounded
# (16-cycle BMC, for scripts/formal_mutants.py). SVA_TASKS picks the tasks;
# a task a file does not have is skipped. rv_dcache and rv_icache carry their
# data model and helper invariants themselves (RV_DCACHE_FORMAL,
# RV_ICACHE_FORMAL); sv2v keeps the assertions only with --exclude=Assert.
SVA_DIR   := $(BUILD)/sva
SVA_JOBS  := axi_master dcache icache
SVA_TASKS ?= safety full live cover

sva:
	@test -x $(FORMAL_BIN)/sby || { echo "SymbiYosys not found in $(FORMAL_BIN): run scripts/install_tools.sh"; exit 1; }
	rm -rf $(SVA_DIR) && mkdir -p $(SVA_DIR)
	sv2v -DSYNTHESIS $(FORMAL_RTL)/mem/rv_axi_master.sv > $(SVA_DIR)/rv_axi_master.v
	sv2v --exclude=Assert -DSYNTHESIS -DRV_DCACHE_FORMAL $(FORMAL_RTL)/mem/rv_dcache.sv \
	  > $(SVA_DIR)/rv_dcache.v
	sv2v --exclude=Assert -DSYNTHESIS -DRV_ICACHE_FORMAL $(FORMAL_RTL)/mem/rv_icache.sv \
	  > $(SVA_DIR)/rv_icache.v
	cp verif/formal/sva/*.sv verif/formal/sva/*.sby $(SVA_DIR)/
	cd $(SVA_DIR) && for j in $(SVA_JOBS); do \
	  tasks=$$(for t in $(SVA_TASKS); do grep -qx "$$t" $$j.sby && echo $$t; done); \
	  PATH=$(FORMAL_BIN):$$PATH sby -f $$j.sby $$tasks > $$j.log 2>&1; done; true
	@mkdir -p $(RESULTS)
	$(PY) scripts/sva_summary.py $(SVA_DIR) $(RESULTS)/sva_report.txt

# ----------------------------------------------------------------------------
# pyuvm testbench (verif/uvm) on rv_top: AXI slave agent with random stalls,
# RVFI monitor, Spike scoreboard per retired instruction, functional coverage
# (cocotb-coverage). The programs: directed, hw, riscv-tests, UVM_SEEDS
# random programs (scripts/gen_random.py) and the riscv-dv programs
# (make riscvdv), dealt over the UVM_CONFIGS (BPRED:ICACHE:DCACHE) and the
# UVM_STALLS (AXI stall percent). Tools: scripts/install_tools.sh (verif-venv,
# Verilator 5.046 for cocotb, riscv-dv).
VENV_PY     ?= $(HOME)/riscv-tools/verif-venv/bin/python
UVM_SEEDS   ?= 300
UVM_FIRST   ?= 1001
UVM_CONFIGS ?= 1:2048:2048 0:2048:2048 1:64:64
UVM_STALLS  ?= 0 30 60
UVM_JOBS    ?= $(shell nproc)
DV_SEEDS    ?= 10
UVM_KNOWN := \
  --known "rv32ui-p-ma_data=misaligned loads/stores trap by design (no hardware misaligned access)" \
  --known "rv32mi-p-pmpaddr=no PMP (machine mode only)" \
  --known "rv32mi-p-breakpoint=no Sdtrig CSRs (Spike keeps tselect)"

check-venv:
	@test -x $(VENV_PY) || { echo "verif-venv not found: run scripts/install_tools.sh"; exit 1; }

# riscv-dv (pygen) programs for this core, validated on Spike
riscvdv: check-venv check-spike
	@mkdir -p $(RESULTS)
	$(VENV_PY) scripts/riscvdv_gen.py --out $(BUILD)/riscvdv --iterations $(DV_SEEDS) > /dev/null
	cp $(BUILD)/riscvdv/rejected.txt $(RESULTS)/riscvdv_rejected.txt

uvm: check-venv check-spike $(DIRECTED_ELFS) $(HW_ELFS) $(ISA_ELFS)
	@test -s $(BUILD)/riscvdv/programs.txt || $(MAKE) --no-print-directory riscvdv
	@mkdir -p $(RESULTS)
	$(VENV_PY) scripts/uvm_run.py --work $(BUILD)/uvm --jobs $(UVM_JOBS) \
	  --elf $(DIRECTED_ELFS) $(HW_ELFS) $(ISA_ELFS) $$(cat $(BUILD)/riscvdv/programs.txt) \
	  --random $(UVM_SEEDS) --first-seed $(UVM_FIRST) --no-spike hpm mmio sysregs $(UVM_KNOWN) \
	  --stall $(UVM_STALLS) --config $(UVM_CONFIGS) \
	  --report $(RESULTS)/uvm_report.txt --cov-report $(RESULTS)/coverage_report.txt \
	  --cov-db $(BUILD)/uvm/coverage.yml

# ----------------------------------------------------------------------------
# Mutation campaign: MUTANTS single-operator mutants of the RTL (fixed seed),
# each run through the self-checking tests and Spike lockstep
MUTANTS ?= 100

mutation: check-spike $(DIRECTED_ELFS) $(HW_ELFS) $(ISA_ELFS)
	@mkdir -p $(RESULTS)
	$(PY) scripts/mutation_campaign.py --build $(BUILD) --count $(MUTANTS) \
	  --report $(RESULTS)/mutation_report.txt

# ----------------------------------------------------------------------------
# Equivalence miters against ultraembedded's riscv_core (verif/equiv;
# scripts/fetch_deps.sh fetches it): bounded proofs that both cores store the
# same value for every symbolic input of each template, with negative controls
equiv:
	@test -d third_party/ultraembedded_riscv/core || { echo "run scripts/fetch_deps.sh"; exit 1; }
	@mkdir -p $(RESULTS)
	$(PY) scripts/equiv_run.py --work $(BUILD)/equiv --report $(RESULTS)/equiv_report.txt

# ----------------------------------------------------------------------------
# Yosys does not parse package imports in module headers or package types in
# ports, so the RTL is converted to Verilog-2005 with sv2v first.
# SYNTH_TOP=rv_top includes the caches (flip-flop arrays: much slower).
SYNTH_TOP ?= rv_core

synth-smoke:
	@command -v sv2v > /dev/null || { echo "synth-smoke: sv2v is not installed (see README, Setup)"; exit 1; }
	@mkdir -p $(BUILD)/syn
	sv2v -DSYNTHESIS $(RTL_FILES) > $(BUILD)/syn/rtl.v
	yosys -q -l $(BUILD)/syn/smoke_$(SYNTH_TOP).log -p \
	  "read_verilog $(BUILD)/syn/rtl.v; synth -top $(SYNTH_TOP) -flatten; stat" > /dev/null
	@grep -E "Number of cells|Number of wire bits" $(BUILD)/syn/smoke_$(SYNTH_TOP).log | tail -2

# ----------------------------------------------------------------------------
# Physical design with OpenROAD-flow-scripts (the openroad/orfs Docker image,
# scripts/install_tools.sh). The top is pnr/rv_chip.sv: rv_top with 512-byte
# caches and only clock, reset and the AXI port. pnr/<PLATFORM>/ holds the
# ORFS config and the SDC; everything runs in $(BUILD)/pnr/<PLATFORM>
# (/work in the container). PNR_TARGET picks an ORFS step (synth, floorplan,
# place, cts, route, finish); empty runs the whole flow. PNR_VARIANT names
# an ORFS FLOW_VARIANT (results in .../rv32im/<variant>/, default base) and
# PNR_ARGS passes ORFS variables, e.g. the clock-gated run:
#   make pnr PNR_VARIANT=cg PNR_ARGS="INFER_CLKGATES=1 INFER_CLKGATES_MIN_NET_SIZE=4"
# PNR_CONFIG picks another configuration file in pnr/<platform>/, e.g.
#   make pnr PNR_CONFIG=config_lowpower.mk PNR_VARIANT=lp
# The gate-level targets below follow PNR_VARIANT.
PLATFORM    ?= sky130hd
PNR_TARGET  ?=
PNR_VARIANT ?= base
PNR_ARGS    ?=
PNR_CONFIG  ?= config.mk
PNR_DIR     := $(BUILD)/pnr
ORFS_IMAGE  ?= $(shell head -1 $(HOME)/riscv-tools/orfs-image.txt 2>/dev/null)
# the base variant keeps the original directory and log names
VSUF        := $(if $(filter base,$(PNR_VARIANT)),,-$(PNR_VARIANT))

pnr:
	@test -n "$(ORFS_IMAGE)" || { echo "ORFS image not installed: run scripts/install_tools.sh"; exit 1; }
	@mkdir -p $(PNR_DIR)/src $(PNR_DIR)/$(PLATFORM)
	@# inputs are replaced only when they change: ORFS reruns every step whose
	@# inputs are newer than its results
	sv2v -DSYNTHESIS $(RTL_FILES) pnr/rv_chip.sv > $(PNR_DIR)/src/rv_chip.v.new
	cmp -s $(PNR_DIR)/src/rv_chip.v.new $(PNR_DIR)/src/rv_chip.v && rm $(PNR_DIR)/src/rv_chip.v.new \
	  || mv $(PNR_DIR)/src/rv_chip.v.new $(PNR_DIR)/src/rv_chip.v
	cp -p pnr/$(PLATFORM)/*.mk pnr/$(PLATFORM)/constraint.sdc $(PNR_DIR)/$(PLATFORM)/
	set -o pipefail; sudo docker run --rm -u $$(id -u):$$(id -g) -e HOME=/tmp \
	  -v $(PNR_DIR):/work $(ORFS_IMAGE) bash -c "source ./env.sh > /dev/null && \
	  make -C flow DESIGN_CONFIG=/work/$(PLATFORM)/$(PNR_CONFIG) WORK_HOME=/work/$(PLATFORM) \
	  FLOW_VARIANT=$(PNR_VARIANT) $(PNR_ARGS) $(PNR_TARGET)" \
	  2>&1 | tee $(PNR_DIR)/$(PLATFORM)/flow$(VSUF)$(if $(PNR_TARGET),_$(PNR_TARGET)).log

# Gate-level simulation of the place-and-route netlist: tb_top with
# -DGATE_LEVEL around rv_chip, the standard cells as functional models that
# Yosys writes from the Liberty file (zero delay: timing is the STA's job).
# The clock-gating cells have no Liberty function, so tb/gl_icg_<platform>.v
# models them. GL_NETLIST may point at another netlist, e.g. the synthesis one.
GL_LIB     := sky130_fd_sc_hd__tt_025C_1v80.lib
GL_DIR     := $(PNR_DIR)/gl
GL_CELLS   := $(GL_DIR)/$(PLATFORM)_cells.v
GL_ICG     := $(wildcard tb/gl_icg_$(PLATFORM).v)
GL_NETLIST ?= $(PNR_DIR)/$(PLATFORM)/results/$(PLATFORM)/rv32im/$(PNR_VARIANT)/6_final.v
GL_SIM     := $(GL_DIR)/sim-$(PLATFORM)$(VSUF)-$(basename $(notdir $(GL_NETLIST)))/Vtb_top

$(GL_CELLS):
	@mkdir -p $(GL_DIR)
	sudo docker run --rm -u $$(id -u):$$(id -g) -v $(PNR_DIR):/work $(ORFS_IMAGE) bash -c \
	  "source ./env.sh > /dev/null && yosys -q -l /work/gl/cells.log -p 'read_liberty \
	  -ignore_miss_func flow/platforms/$(PLATFORM)/lib/$(GL_LIB); write_verilog -noattr \
	  /work/gl/$(PLATFORM)_cells.v'"

$(GL_SIM): $(GL_CELLS) $(GL_ICG) $(GL_NETLIST) tb/tb_top.sv
	@! grep -qE "sky130_fd_sc_hd__s?dlclkp|ICGx" $(GL_NETLIST) || test -n "$(GL_ICG)" || \
	  { echo "the netlist uses clock-gating cells and tb/gl_icg_$(PLATFORM).v is missing"; exit 1; }
	@mkdir -p $(dir $@)
	$(VERILATOR) --binary -O2 -j 0 --timing -Wno-fatal -Wno-lint -Wno-style -DGATE_LEVEL \
	  --top-module tb_top -Mdir $(dir $@) $(GL_CELLS) $(GL_ICG) $(GL_NETLIST) tb/tb_top.sv -o Vtb_top \
	  > $(dir $@)build.log 2>&1 || (tail -20 $(dir $@)build.log; exit 1)

gl: $(GL_SIM) $(ISA_ELFS) $(DIRECTED_ELFS) $(HW_ELFS)
	@mkdir -p $(RESULTS)
	$(PY) scripts/run_tests.py --sim $(GL_SIM) --work $(GL_DIR)/run $(SIM_OPTS) \
	  --report $(RESULTS)/gl_report.txt $(ISA_SKIPS) $(ISA_ELFS) $(DIRECTED_ELFS) $(HW_ELFS)

# CoreMark on the gate-level netlist (the same program as make coremark)
gl-coremark: $(GL_SIM) $(CM_ELF)
	$(PY) scripts/coremark_run.py --sim $(GL_SIM) --elf $(CM_ELF) --work $(GL_DIR)/coremark $(SIM_OPTS) \
	  --label "gate-level $(PLATFORM) netlist ($(notdir $(GL_NETLIST)))" \
	  --report $(RESULTS)/gl_coremark_report.txt

# Power from CoreMark's switching activity on the routed netlist: the
# gate-level simulator built with --trace-saif (Verilator 5.046 from
# scripts/install_tools.sh), CoreMark with -DPOWER_WINDOW (PWR_ITER
# iterations, the timed part only), then report_power in the ORFS container
# (scripts/power.tcl). POWER_TAG names the report: results/power_<tag>.txt.
VERILATOR_SAIF ?= $(HOME)/riscv-tools/verilator/bin/verilator
PWR_ITER   ?= 1
PWR_PERIOD ?= 10
POWER_TAG  ?= $(PLATFORM)
PWR_DIR    := $(PNR_DIR)/power-$(POWER_TAG)
PWR_SIM    := $(PNR_DIR)/gl/saif-$(PLATFORM)$(VSUF)-$(basename $(notdir $(GL_NETLIST)))/Vtb_top
PWR_ELF    := $(BUILD)/coremark/coremark-power-i$(PWR_ITER).elf
PWR_DESIGN := $(dir $(GL_NETLIST))

$(PWR_ELF): $(CM_DEPS)
	@mkdir -p $(dir $@)
	$(CM_CC) -DITERATIONS=$(PWR_ITER) -DPOWER_WINDOW $(CM_SRCS) -lgcc -o $@

$(PWR_SIM): $(GL_CELLS) $(GL_ICG) $(GL_NETLIST) tb/tb_top.sv
	@! grep -qE "sky130_fd_sc_hd__s?dlclkp|ICGx" $(GL_NETLIST) || test -n "$(GL_ICG)" || \
	  { echo "the netlist uses clock-gating cells and tb/gl_icg_$(PLATFORM).v is missing"; exit 1; }
	@test -x $(VERILATOR_SAIF) || { echo "Verilator with SAIF not found: run scripts/install_tools.sh"; exit 1; }
	@mkdir -p $(dir $@)
	@# --trace-underscore: the netlist's nets and cells are named _123_, which
	@# Verilator leaves out of traces by default
	$(VERILATOR_SAIF) --binary -O2 -j 0 --timing --trace-saif --trace-underscore \
	  -Wno-fatal -Wno-lint -Wno-style \
	  -DGATE_LEVEL --top-module tb_top -Mdir $(dir $@) $(GL_CELLS) $(GL_ICG) $(GL_NETLIST) tb/tb_top.sv \
	  -o Vtb_top > $(dir $@)build.log 2>&1 || (tail -20 $(dir $@)build.log; exit 1)

gl-power: $(PWR_SIM) $(PWR_ELF)
	$(PY) scripts/power_run.py --sim $(PWR_SIM) --elf $(PWR_ELF) --work $(PWR_DIR) \
	  --pnr-dir $(PNR_DIR) --image $(ORFS_IMAGE) --lib flow/platforms/$(PLATFORM)/lib/$(GL_LIB) \
	  --design $(PWR_DESIGN) --iterations $(PWR_ITER) --period-ns $(PWR_PERIOD) \
	  --label "$(PLATFORM) $(notdir $(GL_NETLIST)) ($(POWER_TAG))" \
	  --report $(RESULTS)/power_$(POWER_TAG).txt

# riscv-arch-test through RISCOF on the gate-level netlist (signatures against Spike)
gl-compliance: $(GL_SIM)
	$(MAKE) --no-print-directory compliance SIM=$(GL_SIM) RF_WORK=$(GL_DIR)/riscof \
	  RESULTS=$(GL_DIR)/results
	@mkdir -p $(RESULTS)
	cp $(GL_DIR)/results/compliance_report.txt $(RESULTS)/gl_compliance_report.txt

clean:
	rm -rf $(BUILD)
