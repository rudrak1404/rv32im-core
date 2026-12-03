#!/usr/bin/env python3
"""Summarise an OpenROAD-flow-scripts run from its metrics files.

  pnr_summary.py --work DIR --platform P [--variant V] [--report FILE]
                 [--log docs/timing_log.md --change "what changed"]

DIR is $(BUILD)/pnr/<platform> (make pnr). Reads the per-step metrics ORFS
writes (logs/<platform>/rv32im/base/*.json) and the worst setup path from
the final report, prints a summary, writes it to --report, and with --log
appends one row to the timing-closure log. Every number comes from ORFS.
Times are in the platform's unit (ns for sky130hd, ps for asap7).
"""
import argparse
import datetime
import json
import os
import re

UNIT = {"sky130hd": "ns", "asap7": "ps"}


def load(base, step):
    p = os.path.join(base, "logs", step + ".json")
    return json.load(open(p)) if os.path.exists(p) else {}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--platform", required=True)
    ap.add_argument("--report")
    ap.add_argument("--log")
    ap.add_argument("--change", default="")
    ap.add_argument("--variant", default="base", help="ORFS FLOW_VARIANT (make pnr PNR_VARIANT)")
    a = ap.parse_args()
    unit = UNIT.get(a.platform, "ns")
    sub = os.path.join(a.platform, "rv32im", a.variant)
    base = os.path.join(a.work)
    logs = os.path.join(base, "logs", sub)
    fin = json.load(open(os.path.join(logs, "6_report.json")))
    fp = json.load(open(os.path.join(logs, "2_1_floorplan.json")))
    rt = json.load(open(os.path.join(logs, "5_2_route.json")))
    sdc = open(os.path.join(base, "constraint.sdc")).read()
    period = float(re.search(r"set clk_period\s+([\d.]+)", sdc).group(1))

    rpt = open(os.path.join(base, "reports", sub, "6_finish.rpt")).read()
    # the setup path (one with a "library setup time") with the least slack
    setup_paths = []
    for blk in re.split(r"(?=Startpoint: )", rpt)[1:]:
        m = re.match(r"Startpoint: (\S+).*?Endpoint: (\S+)", blk, re.S)
        s = re.search(r"(-?[\d.]+)\s+slack \((?:MET|VIOLATED)\)", blk)
        if m and s and "library setup time" in blk:
            setup_paths.append((float(s.group(1)), f"{m.group(1)} -> {m.group(2)}"))
    path = min(setup_paths)[1] if setup_paths else "?"

    v = {
        "period": period,
        "fmax_mhz": fin.get("finish__timing__fmax", 0) / 1e6,
        "setup_ws": fin.get("finish__timing__setup__ws"),
        "setup_tns": fin.get("finish__timing__setup__tns"),
        "setup_viol": fin.get("finish__timing__drv__setup_violation_count"),
        "hold_ws": fin.get("finish__timing__hold__ws"),
        "hold_viol": fin.get("finish__timing__drv__hold_violation_count"),
        "slew": fin.get("finish__timing__drv__max_slew"),
        "cap": fin.get("finish__timing__drv__max_cap"),
        "fanout": fin.get("finish__timing__drv__max_fanout"),
        "skew": fin.get("finish__clock__skew__setup"),
        "cell_area": fin.get("finish__design__instance__area"),
        "flops": fin.get("finish__design__instance__count__class:sequential_cell"),
        "core_area": fp.get("floorplan__design__core__area"),
        "die_area": fp.get("floorplan__design__die__area"),
        "power_w": fin.get("finish__power__total"),
        "route_drc": rt.get("detailedroute__route__drc_errors"),
    }
    ok = (v["setup_ws"] >= 0 and v["hold_ws"] >= 0 and not v["slew"] and not v["cap"]
          and not v["fanout"] and v["route_drc"] == 0)
    text = "\n".join([
        f"{a.platform}: clock period {period:g} {unit}, fmax {v['fmax_mhz']:.1f} MHz "
        f"({'meets every check' if ok else 'NOT CLOSED'})",
        f"  setup: worst slack {v['setup_ws']:.3f} {unit}, total {v['setup_tns']:.3f} {unit}, "
        f"{v['setup_viol']} violating endpoints",
        f"  hold:  worst slack {v['hold_ws']:.3f} {unit}, {v['hold_viol']} violating endpoints",
        f"  max slew / cap / fanout violations: {v['slew']} / {v['cap']} / {v['fanout']}",
        f"  clock skew {v['skew']:.3f} {unit}",
        f"  cell area {v['cell_area']:,.0f} um^2 in a core of {v['core_area']:,.0f} um^2 "
        f"(die {v['die_area']:,.0f} um^2); {v['flops']:,} flip-flops",
        f"  detailed-route DRC errors: {v['route_drc']}",
        f"  power {1000 * v['power_w']:.1f} mW (ORFS default activity, not a workload)",
        f"  worst setup path: {path}",
    ]) + "\n"
    print(text, end="")
    if a.report:
        with open(a.report, "w", newline="\n") as f:
            f.write(text)
    if a.log:
        lines = open(a.log).read().rstrip("\n").split("\n")
        n = sum(1 for l in lines if re.match(r"\| \d+ \|", l)) + 1
        short = path.replace("u_top.", "").replace("$_DFFE_PN0P_", "").replace("$_DFFE_PN0N_", "")
        short = re.sub(r"\$_[A-Z0-9_]+", "", short)
        row = (f"| {n} | {datetime.date.today()} | {a.platform} | {period:g} | {a.change} | "
               f"{v['setup_ws']:.3f} | {v['setup_tns']:.3f} | {v['hold_ws']:.3f} | "
               f"{v['cell_area']:,.0f} | {short} |")
        with open(a.log, "a", newline="\n") as f:
            f.write(row + "\n")
    return 0


if __name__ == "__main__":
    main()
