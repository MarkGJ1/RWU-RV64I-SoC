# -----------------------------------------------------------------------------
# synth_bus_top.tcl : synthesize the bus top level on its own and check the result
#
#   batch: vivado -mode batch -source tcl/bus-top/synth_bus_top.tcl
#   GUI  : Tools > Run Tcl Script... (or "source" in the Tcl console)
#
# 1. Creates a fresh project in build/bus-top/synth/ with the RTL of bus_top.
# 2. Runs synthesis for the Zybo (1st gen). "Out of context" means without I/O pins:
#    bus_top is an inner block and has far more ports than the chip has pins.
# 3. Writes the reports to build/bus-top/synth/reports/.
# 4. Prints a summary with PASS or FAIL.
#
# FAIL means: synthesis stopped, or there are errors, critical warnings or latches.
# Timing is shown separately. It is an estimate before placement, for the clock in
# bus_top_synth.xdc. In the GUI the synthesized design stays open.
# -----------------------------------------------------------------------------
source [file join [file dirname [file normalize [info script]]] bus_top_sim.tcl]

namespace eval bus_synth {
    # the RTL files are the same as in the simulation (see bus_top_sim.tcl)
    variable rtl     [dict get $::bus_axil::tests bus_top_directed rtl]
    variable xdc     [file join $::bus_axil::script_dir bus_top_synth.xdc]
    variable dir     [file join $::bus_axil::build_dir synth]
    variable reports [file join $dir reports]
}

proc bus_synth::read_file {name} {
    set fh [open $name r]
    set text [read $fh]
    close $fh
    return $text
}

# One row of the utilization report, as "used of available (percent)".
proc bus_synth::used {text row} {
    foreach line [split $text \n] {
        set cells [lmap c [split $line |] {string trim $c}]
        if {[string trimright [lindex $cells 1] *] eq $row} {
            return "[lindex $cells 2] of [lindex $cells end-2] ([lindex $cells end-1] %)"
        }
    }
    return "not found, see utilization.rpt"
}

proc bus_synth::run {} {
    variable rtl
    variable xdc
    variable dir
    variable reports

    # ---- project
    if {[llength [get_projects -quiet]] > 0} { close_project }
    create_project bus_top_synth $dir -part $::bus_axil::part -force
    file mkdir $reports
    set files {}
    foreach f $rtl { lappend files [file join $::bus_axil::src_dir $f] }
    add_files -norecurse -fileset sources_1 $files
    set_property file_type SystemVerilog [get_files $files]
    add_files -norecurse -fileset constrs_1 $xdc
    set_property top bus_top [get_filesets sources_1]
    update_compile_order -fileset sources_1

    # ---- synthesis
    set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {-mode out_of_context} \
        -objects [get_runs synth_1]
    launch_runs synth_1
    catch {wait_on_run synth_1}                     ;# a failed run is reported below

    set log [file join [get_property DIRECTORY [get_runs synth_1]] runme.log]
    set status [get_property STATUS [get_runs synth_1]]
    if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
        puts "bus_synth: FAIL  synthesis did not finish ($status). See $log"
        return FAIL
    }
    set text [read_file $log]
    set errors   [regexp -all -line {^ERROR:} $text]
    set critical [regexp -all -line {^CRITICAL WARNING:} $text]
    set warnings [regexp -all -line {^WARNING:} $text]

    # ---- reports
    open_run synth_1 -name synth_1
    report_utilization               -file [file join $reports utilization.rpt]
    report_utilization -hierarchical -file [file join $reports utilization_per_module.rpt]
    report_timing_summary            -file [file join $reports timing.rpt]
    set util    [read_file [file join $reports utilization.rpt]]
    set latches [llength [get_cells -hierarchical -quiet -filter {REF_NAME =~ LD*}]]
    set slack   [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
    set period  [get_property PERIOD [get_clocks ACLK]]

    # ---- summary
    set result [expr {$errors + $critical + $latches == 0 ? "PASS" : "FAIL"}]
    if {![string is double -strict $slack]} {
        set timing "no timing path found, see timing.rpt"
    } else {
        set met [expr {$slack >= 0 ? "met" : "NOT met"}]
        set timing "$met, worst slack $slack ns at a clock period of $period ns"
    }
    puts "---------------------------------------------------------------"
    puts "bus_synth: LUTs              [used $util {Slice LUTs}]"
    puts "bus_synth: flip-flops        [used $util {Slice Registers}]"
    puts "bus_synth: latches           $latches"
    puts "bus_synth: errors            $errors"
    puts "bus_synth: critical warnings $critical"
    puts "bus_synth: warnings          $warnings"
    puts "bus_synth: timing            $timing"
    puts "bus_synth: reports           $reports"
    puts "bus_synth: log               $log"
    puts "bus_synth: $result  bus_top synthesis"
    puts "---------------------------------------------------------------"
    return $result
}

set bus_synth_result [bus_synth::run]
if {![bus_axil::is_gui]} {
    close_project
    exit [expr {$bus_synth_result eq "PASS" ? 0 : 1}]
}
