"""RISCOF DUT plugin: run riscv-arch-test programs on the core's Verilator testbench.

Config keys (section [rv32im_core] of config.ini):
  pluginpath  this directory
  ispec/pspec ISA and platform YAML
  sim         path to the built Vtb_top
  jobs        parallel jobs
"""
import os

import riscof.utils as utils
from riscof.pluginTemplate import pluginTemplate


class rv32im_core(pluginTemplate):
    __model__ = "rv32im_core"
    __version__ = "1.0"

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        config = kwargs.get("config")
        if config is None:
            raise SystemExit("rv32im_core: missing config section")
        self.sim = config["sim"]
        self.num_jobs = str(config.get("jobs", 1))
        self.pluginpath = os.path.abspath(config["pluginpath"])
        self.isa_spec = os.path.abspath(config["ispec"])
        self.platform_spec = os.path.abspath(config["pspec"])

    def initialise(self, suite, work_dir, archtest_env):
        self.work_dir = work_dir
        self.suite_dir = suite
        # -mno-relax: arch_test.h aligns code under ".option rvc", and with
        # linker relaxation the padding keeps 2-byte c.nop instructions,
        # which a core without the C extension cannot execute.
        self.compile_cmd = ("riscv64-unknown-elf-gcc -march={0} -mabi=ilp32 -static -mcmodel=medany "
                            "-mno-relax -fvisibility=hidden -nostdlib -nostartfiles -g "
                            "-T " + self.pluginpath + "/env/link.ld "
                            "-I " + self.pluginpath + "/env/ -I " + archtest_env + " {1} -o my.elf {2}")

    def build(self, isa_yaml, platform_yaml):
        pass

    def runTests(self, testList):
        makefile = os.path.join(self.work_dir, "Makefile." + self.name[:-1])
        if os.path.exists(makefile):
            os.remove(makefile)
        make = utils.makeUtil(makefilePath=makefile)
        make.makeCommand = "make -k -j" + self.num_jobs
        elf2hex = os.path.join(self.pluginpath, "elf2hex.py")
        for testname in testList:
            t = testList[testname]
            sig = os.path.join(t["work_dir"], self.name[:-1] + ".signature")
            macros = " -D" + " -D".join(t["macros"])
            march = t["isa"].lower()
            if "zifencei" not in march:
                march += "_zifencei"
            if "zicsr" not in march:
                march += "_zicsr"
            compile_cmd = self.compile_cmd.format(march, t["test_path"], macros)
            run = ("riscv64-unknown-elf-objcopy -O binary my.elf my.bin && "
                   f"python3 {elf2hex} my.bin my.hex && "
                   "SYM=$$(riscv64-unknown-elf-nm my.elf) && "
                   "TOHOST=$$(echo \"$$SYM\" | awk '$$3==\"tohost\"{print $$1}') && "
                   "BEGIN=$$(echo \"$$SYM\" | awk '$$3==\"begin_signature\"{print $$1}') && "
                   "END=$$(echo \"$$SYM\" | awk '$$3==\"end_signature\"{print $$1}') && "
                   f"{self.sim} +hex=my.hex +tohost=$$TOHOST +sig_begin=$$BEGIN +sig_end=$$END "
                   f"+signature={sig} +max_cycles=20000000 +quiet > dut.log 2>&1")
            make.add_target(f"@cd {t['work_dir']}; {compile_cmd}; {run};")
        make.execute_all(self.work_dir)
