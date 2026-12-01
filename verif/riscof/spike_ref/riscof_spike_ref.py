"""RISCOF reference plugin: Spike configured like the core (docs/spec.md).

Config keys (section [spike_ref] of config.ini):
  pluginpath  this directory
  spike       path to the spike binary
  env         directory holding model_test.h and link.ld (shared with the DUT)
  jobs        parallel jobs
"""
import os

import riscof.utils as utils
from riscof.pluginTemplate import pluginTemplate

SPIKE_FLAGS = ("--isa=rv32im_zicsr_zifencei_zicntr --priv=m --pmpregions=0 --triggers=0 "
               "--wfi-as-nop -m0x80000000:0x10000000")


class spike_ref(pluginTemplate):
    __model__ = "spike"
    __version__ = "7df94dc"

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        config = kwargs.get("config")
        if config is None:
            raise SystemExit("spike_ref: missing config section")
        self.spike = config["spike"]
        self.env = os.path.abspath(config["env"])
        self.num_jobs = str(config.get("jobs", 1))
        self.pluginpath = os.path.abspath(config["pluginpath"])

    def initialise(self, suite, work_dir, archtest_env):
        self.work_dir = work_dir
        self.suite_dir = suite
        # -mno-relax: see the DUT plugin (no c.nop alignment padding).
        self.compile_cmd = ("riscv64-unknown-elf-gcc -march={0} -mabi=ilp32 -static -mcmodel=medany "
                            "-mno-relax -fvisibility=hidden -nostdlib -nostartfiles -g "
                            "-T " + self.env + "/link.ld "
                            "-I " + self.env + "/ -I " + archtest_env + " {1} -o ref.elf {2}")

    def build(self, isa_yaml, platform_yaml):
        pass

    def runTests(self, testList, cgf_file=None, header_file=None):
        makefile = os.path.join(self.work_dir, "Makefile." + self.name[:-1])
        if os.path.exists(makefile):
            os.remove(makefile)
        make = utils.makeUtil(makefilePath=makefile)
        make.makeCommand = "make -k -j" + self.num_jobs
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
            # Spike has no instruction limit: a test that traps with mtvec
            # unset loops forever, so each run is bounded.
            run = (f"timeout 600 {self.spike} {SPIKE_FLAGS} +signature={sig} +signature-granularity=4 "
                   "ref.elf > ref.log 2>&1")
            make.add_target(f"@cd {t['work_dir']}; {compile_cmd}; {run};")
        make.execute_all(self.work_dir)
