# power.tcl - power of a routed design at the typical corner (OpenROAD).
#
# Run by scripts/power_run.py inside the ORFS container. Inputs from the
# environment: LIB (Liberty), ODB, SDC, SPEF (the routed design), SAIF (the
# switching activity from simulation) and SCOPE (the DUT instance in it).
# Prints the power report twice: with OpenSTA's default activity (as ORFS
# reports it) and with the simulated activity.

read_liberty $::env(LIB)
read_db $::env(ODB)
read_sdc $::env(SDC)
read_spef $::env(SPEF)

puts "=== POWER default activity"
report_power -digits 6

read_saif -scope $::env(SCOPE) $::env(SAIF)
puts "=== ANNOTATION"
if {[catch {report_activity_annotation} err]} { puts "report_activity_annotation: $err" }
puts "=== POWER simulated activity"
report_power -digits 6
puts "=== END"
