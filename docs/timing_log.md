# Timing-closure log

One line per place-and-route run: what changed, and the result. Filled in from
ORFS reports only (week 6). Times are in the platform's unit: ns for sky130hd, ps
for asap7.

| # | Date | Platform | Clock target | Change | Setup WNS | TNS | Hold WNS | Area (um^2) | Worst path |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 2026-12-02 | sky130hd | 10 | first run: 512 B caches, utilization 40 %, default repair | -0.051 | -0.093 | 0.361 | 845,774 | u_core.w_rd[3] -> u_core.u_mul.p_lo_q[47] |
| 2 | 2026-12-02 | sky130hd | 10 | repair with margin: setup +0.2 ns, slew and cap 20 % | 0.258 | 0.000 | 0.453 | 852,922 | u_core.w_rd[4] -> u_core.u_mul.p_hi_q[46] |
| 3 | 2026-12-03 | asap7 | 1000 | first run: 512 B caches, utilization 40 %, default repair, 4 routing threads | -2.833 | -4.251 | 24.045 | 13,453 | u_dcache.p_addr[6] -> u_core.u_csr.hpm_q[126] |
| 4 | 2026-12-03 | asap7 | 1000 | repair with margin: setup +20 ps, slew and cap 20 % (setup closes; 34 pins on 3 nets still over max slew after detailed routing) | 11.005 | 0.000 | 23.421 | 13,470 | u_dcache.p_addr[6] -> u_core.u_csr.minstret_q[62] |
| 5 | 2026-12-03 | asap7 | 1000 | slew margin 40 % (slew clean; setup +20 ps after global routing, -10.7 ps after detailed routing) | -10.661 | -23.205 | 22.939 | 13,551 | u_dcache.p_addr[6] -> u_core.u_csr.hpm_q[126] |
| 6 | 2026-12-03 | asap7 | 1000 | setup margin 50 ps, slew margin 40 % | 36.740 | 0.000 | 28.302 | 13,530 | u_core.e_instr[23] -> u_core.g_bpred.u_bpred.btb_tag[53][16] |
