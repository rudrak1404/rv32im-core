"""pyuvm test: run the programs of a manifest one after the other.

Between programs the DUT is reset and the memory reloaded, so one simulator
process runs a whole shard of programs. scripts/uvm_run.py writes the
manifest and reads the results; environment variables:

  RV_MANIFEST   {"max_cycles": N, "programs": [{"name", "image", "tohost",
                "spike", "stall", "seed"}, ...]}
  RV_RESULTS    per-program results (JSON) written here
  RV_COVERAGE   coverage database (YAML) written here
"""
import json
import os
import time

import cocotb
import pyuvm
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, First, Timer
from cocotb_coverage.coverage import coverage_db
from pyuvm import uvm_test

from .coverage import sample_events
from .env import RvEnv
from .scoreboard import ProgramState


@pyuvm.test()
class ProgramTest(uvm_test):

    def build_phase(self):
        self.env = RvEnv("env", self)

    async def run_phase(self):
        self.raise_objection()
        dut = cocotb.top
        cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
        man = json.load(open(os.environ["RV_MANIFEST"]))
        results = []
        for p in man["programs"]:
            results.append(await self.run_program(dut, p, man.get("max_cycles", 2_000_000)))
            if results[-1]["status"] != "PASS":
                self.logger.error(f"{p['name']}: {results[-1]['status']} {results[-1]['detail']}")
        with open(os.environ["RV_RESULTS"], "w") as f:
            json.dump(results, f, indent=1)
        coverage_db.export_to_yaml(os.environ["RV_COVERAGE"])
        self.drop_objection()

    async def run_program(self, dut, p, max_cycles):
        env = self.env
        t0 = time.time()
        state = ProgramState(int(p["tohost"], 16))
        dut.rst_n.value = 0
        env.mem.load(p["image"])
        env.axi.start_program(env.mem, state, p.get("stall", 0), p.get("seed", 1))
        env.sb.start_program(state, p.get("spike"))
        env.rvfi.start_program()
        env.isa_cov.start_program()
        for _ in range(3):
            await FallingEdge(dut.clk)
        dut.rst_n.value = 1

        await First(state.done.wait(), Timer(max_cycles * 10, unit="ns"))

        if state.failure is not None:
            status, detail = "FAIL", state.failure
        elif not state.done.is_set():
            status, detail = "TIMEOUT", f"after {env.rvfi.cycles} cycles"
        elif state.exit_value != 1:
            status, detail = "FAIL", f"test reported code {state.exit_value >> 1}"
        else:
            status, detail = "PASS", ""
        sample_events(env.rvfi.events)
        return {"name": p["name"], "status": status, "detail": detail,
                "cycles": env.rvfi.cycles, "retired": env.sb.retired,
                "compared": env.sb.idx if p.get("spike") else None, "masked": env.sb.masked,
                "stall": p.get("stall", 0), "console": "".join(env.mem.console),
                "seconds": round(time.time() - t0, 2)}
