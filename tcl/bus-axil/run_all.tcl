# Run every bus-axil testbench in xsim, one fresh project each, and print a summary.
#   vivado -mode batch -source tcl/bus-axil/run_all.tcl
#   vivado -mode batch -source tcl/bus-axil/run_all.tcl -tclargs axil_xbar axil_system
# With -tclargs only the named tests run. Exit code 0 only if all of them pass.
# Projects: build/bus-axil/<test>/. See README.md in this folder.
source [file join [file dirname [file normalize [info script]]] bus_axil_sim.tcl]

set names [expr {[info exists ::argv] && [llength $::argv] > 0 ? $::argv : [bus_axil::test_names]}]
set results {}
foreach t $names {
    if {[catch {bus_axil::run $t} r]} { set r [list FAIL $r] }
    lappend results $t $r
    # the GUI keeps a project open after a run; run_all always moves on
    catch {close_sim -force}
    if {[llength [get_projects -quiet]] > 0} { close_project }
}

set failed 0
puts "\n======== bus-axil simulation summary ========"
foreach {t r} $results {
    puts [format "  %-4s  %-22s %s" [lindex $r 0] $t [lindex $r 1]]
    if {[lindex $r 0] ne "PASS"} { incr failed }
}
puts "  [expr {[llength $results] / 2 - $failed}] of [expr {[llength $results] / 2}] passed"
puts "============================================="

if {![bus_axil::is_gui]} { exit [expr {$failed == 0 ? 0 : 1}] }
