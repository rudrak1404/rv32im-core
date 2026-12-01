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
#   make synth-smoke sv2v + Yosys generic synthesis: cell count only
#   make all         lint + unit + isa + directed + hw
#
# Configuration (make <target> VAR=value):
#   CACHED=1          core + I-cache + D-cache + AXI4-Lite master (default);
#                     CACHED=0 is the core alone with tightly coupled memories
#   BPRED=1           branch predictor on (default); BPRED=0 predicts PC + 4
#   ICACHE=2048       instruction / data cache size in bytes (CACHED=1);
#   DCACHE=2048       e.g. 64 for 4-line caches that evict all the time
#   SIMARGS=...       extra simulator plusargs, e.g. SIMARGS=+axi_stall=30
#   RESULTS=results   directory for the reports
#
# Not yet available (tools not installed): make formal (SymbiYosys),
# make pnr (ORFS), make uvm (commercial simulator).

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

.PHONY: all lint unit sim isa directed hw perf negctl check-spike lockstep random compliance synth-smoke clean

all: lint unit isa directed hw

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

clean:
	rm -rf $(BUILD)
