"""The environment: AXI slave agent, RVFI monitor, scoreboard, coverage.

   AXI slave agent --ap--> AxiCoverage
   RVFI monitor ----ap--> Scoreboard (Spike + RVFI checks)
                    \---> IsaCoverage
   (the monitor's per-program event counts go to coverage.sample_events)
"""
from pyuvm import uvm_env

from .axi_agent import AxiSlaveAgent
from .coverage import AxiCoverage, IsaCoverage
from .memory import Memory
from .monitors import RvfiMonitor
from .scoreboard import Scoreboard


class RvEnv(uvm_env):

    def build_phase(self):
        self.mem = Memory()
        self.axi = AxiSlaveAgent("axi", self)
        self.rvfi = RvfiMonitor("rvfi", self)
        self.sb = Scoreboard("sb", self)
        self.isa_cov = IsaCoverage("isa_cov", self)
        self.axi_cov = AxiCoverage("axi_cov", self)

    def connect_phase(self):
        self.rvfi.ap.connect(self.sb.analysis_export)
        self.rvfi.ap.connect(self.isa_cov.analysis_export)
        self.axi.ap.connect(self.axi_cov.analysis_export)
