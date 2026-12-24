# -----------------------------------------------------------------------------
# bus_axil_sim.tcl : shared procedures for the bus-axil Vivado simulation scripts
#
# Not run on its own. The sim_*.tcl scripts next to it source this file and call
#   bus_axil::run <test>
# which
#   1. creates a fresh Vivado project in build/bus-axil/<test>/ (repo root),
#   2. adds the RTL from src/bus-axil/ and the testbench from tb/bus-axil/,
#   3. sets the testbench as simulation top (plus generics and plusargs),
#   4. runs the behavioural simulation in xsim until $finish,
#   5. reads simulate.log and reports PASS / FAIL.
#
# In batch mode the project is closed afterwards; in the GUI it stays open with
# the waveform window, so you can add signals and rerun ("relaunch"). If there is a
# layout file waves/<test>.tcl, the GUI shows its signal groups.
#
# Written for Vivado 2024.1 (xsim). Target part: Zybo (1st gen), xc7z010clg400-1.
# The part only matters for synthesis; simulation runs with any installed part.
# -----------------------------------------------------------------------------

namespace eval bus_axil {
    variable script_dir [file dirname [file normalize [info script]]]
    variable repo_root  [file normalize [file join $script_dir .. ..]]
    variable src_dir    [file join $repo_root src bus-axil]
    variable tb_dir     [file join $repo_root tb bus-axil]
    variable build_dir  [file join $repo_root build bus-axil]
    variable waves_dir  [file join $script_dir waves]
    variable part       xc7z010clg400-1

    # One entry per test:
    #   top       testbench module (simulation top)
    #   tb        testbench file, relative to tb/bus-axil/ (directed/ or regression/)
    #   rtl       synthesizable RTL from src/bus-axil/ (design sources)
    #   sim_rtl   simulation-only models from src/bus-axil/ (simulation sources)
    #   generic   top-level parameter overrides, e.g. {REG=0}
    #   plusargs  run-time arguments read with $value$plusargs / $test$plusargs
    # The plusargs below are the testbench defaults, written out so that you can
    # see (and change) them in one place. Add VCD to any test to dump tb.vcd.
    variable tests [dict create \
        axil_skid_directed {
            top tb_axil_skid_directed  tb directed/tb_axil_skid_directed.sv
            rtl {axil_skid.sv}  sim_rtl {}
            generic {}  plusargs {}
        } \
        axil_slave_bpi_directed {
            top tb_axil_slave_bpi_directed  tb directed/tb_axil_slave_bpi_directed.sv
            rtl {axil_slave_bpi.sv}  sim_rtl {bpi_regfile_stub.sv}
            generic {}  plusargs {}
        } \
        axil_master_bpi_directed {
            top tb_axil_master_bpi_directed  tb directed/tb_axil_master_bpi_directed.sv
            rtl {axil_master_bpi.sv}  sim_rtl {}
            generic {}  plusargs {}
        } \
        axil_xbar_directed {
            top tb_axil_xbar_directed  tb directed/tb_axil_xbar_directed.sv
            rtl {axil_xbar.sv axil_skid.sv}  sim_rtl {}
            generic {}  plusargs {}
        } \
        axil_skid {
            top tb_axil_skid  tb regression/tb_axil_skid.sv
            rtl {axil_skid.sv}  sim_rtl {}
            generic {}  plusargs {SEED=1 NUM=20000}
        } \
        axil_skid_reg0 {
            top tb_axil_skid  tb regression/tb_axil_skid.sv
            rtl {axil_skid.sv}  sim_rtl {}
            generic {REG=0}  plusargs {SEED=1 NUM=20000}
        } \
        axil_slave_bpi {
            top tb_axil_slave_bpi  tb regression/tb_axil_slave_bpi.sv
            rtl {axil_slave_bpi.sv}  sim_rtl {bpi_regfile_stub.sv}
            generic {}  plusargs {SEED=1}
        } \
        axil_master_bpi {
            top tb_axil_master_bpi  tb regression/tb_axil_master_bpi.sv
            rtl {axil_master_bpi.sv}  sim_rtl {}
            generic {}  plusargs {SEED=1}
        } \
        axil_master_slave {
            top tb_axil_master_slave  tb regression/tb_axil_master_slave.sv
            rtl {axil_master_bpi.sv axil_slave_bpi.sv}  sim_rtl {bpi_regfile_stub.sv}
            generic {}  plusargs {SEED=1 NUM=1500}
        } \
        axil_xbar {
            top tb_axil_xbar  tb regression/tb_axil_xbar.sv
            rtl {axil_xbar.sv axil_skid.sv}  sim_rtl {}
            generic {}  plusargs {SEED=1}
        } \
        axil_system {
            top tb_axil_system  tb regression/tb_axil_system.sv
            rtl {axil_master_bpi.sv axil_slave_bpi.sv axil_xbar.sv axil_skid.sv}  sim_rtl {bpi_regfile_stub.sv}
            generic {}  plusargs {SEED=1 NUM=800}
        } \
    ]
}

# All test names, in a sensible order (directed tests first, system test last).
proc bus_axil::test_names {} {
    variable tests
    return [dict keys $tests]
}

# True when Vivado runs with its GUI (vivado -mode gui, or the default mode).
proc bus_axil::is_gui {} {
    return [expr {[info exists ::rdi::mode] && $::rdi::mode eq "gui"}]
}

# Create the project for one test. Overwrites build/bus-axil/<test>/.
proc bus_axil::create {test} {
    variable tests
    variable src_dir
    variable tb_dir
    variable build_dir
    variable part

    if {![dict exists $tests $test]} {
        error "bus_axil: unknown test '$test'. Known tests: [test_names]"
    }
    set t [dict get $tests $test]

    # Vivado holds one project at a time
    if {[llength [get_projects -quiet]] > 0} { close_project }

    set proj_dir [file join $build_dir $test]
    create_project $test $proj_dir -part $part -force
    set_property target_language Verilog [current_project]
    set_property simulator_language Mixed [current_project]

    # design sources (synthesizable RTL)
    set rtl {}
    foreach f [dict get $t rtl] { lappend rtl [file join $src_dir $f] }
    add_files -norecurse -fileset sources_1 $rtl
    set_property file_type SystemVerilog [get_files $rtl]

    # simulation sources: sim-only models + testbench
    set sim {}
    foreach f [dict get $t sim_rtl] { lappend sim [file join $src_dir $f] }
    lappend sim [file join $tb_dir [dict get $t tb]]
    add_files -norecurse -fileset sim_1 $sim
    set_property file_type SystemVerilog [get_files $sim]

    set sim_1 [get_filesets sim_1]
    set_property top [dict get $t top] $sim_1
    set_property top_lib xil_defaultlib $sim_1
    if {[llength [dict get $t generic]] > 0} {
        set_property generic [dict get $t generic] $sim_1
    }

    # run until the testbench calls $finish
    set_property -name xsim.simulate.runtime -value {-all} -objects $sim_1
    set more {}
    foreach a [dict get $t plusargs] { append more " -testplusarg $a" }
    set_property -name xsim.simulate.xsim.more_options -value [string trim $more] -objects $sim_1
    # keep every signal in the waveform database (GUI only, costs speed in batch)
    set_property -name xsim.simulate.log_all_signals -value [is_gui] -objects $sim_1

    update_compile_order -fileset sources_1
    update_compile_order -fileset sim_1
    return $proj_dir
}

# Read xsim's log and decide PASS / FAIL.
# Each testbench ends with a line starting "PASS" / "TEST PASSED" or "FAIL" /
# "TEST FAILED". No such line (crash, compile error, timeout) counts as FAIL.
proc bus_axil::check_log {log} {
    if {![file exists $log]} { return [list FAIL "no simulate.log ($log)"] }
    set fh [open $log r]
    set text [read $fh]
    close $fh
    # a FAIL line anywhere wins over a PASS line
    if {[regexp -line {^\s*(FAIL|TEST FAILED)\M.*$} $text m]} {
        return [list FAIL [string trim $m]]
    }
    if {[regexp -line {^\s*(PASS|TEST PASSED)\M.*$} $text m]} {
        return [list PASS [string trim $m]]
    }
    return [list FAIL "no PASS/FAIL line in $log"]
}

# ---- waveform layout (used by the files in waves/) ---------------------------
# Add one signal to the waveform, optionally into a group.
#   path   full signal path; may end in a bit range, e.g. /tb/s_AWADDR[63:32]
#   radix  hex, bin, unsigned ... or "" for Vivado's default (state names for an FSM)
#   label  name shown in the waveform
# add_wave cannot add a bit range, so a range is built as a virtual bus, bit by bit.
proc bus_axil::add_signal {group path radix label} {
    set opts {}
    if {$group ne ""} { lappend opts -into $group }
    if {$radix ne ""} { lappend opts -radix $radix }
    set w ""
    if {[regexp {^(.*)\[(\d+):(\d+)\]$} $path -> base msb lsb]} {
        if {[llength [get_objects -quiet $base]] > 0} {
            set w [add_wave_virtual_bus {*}$opts $label]
            for {set i $msb} {$i >= $lsb} {incr i -1} { add_wave -into $w "$base\[$i\]" }
        }
    } else {
        catch {set w [add_wave {*}$opts -name $label [list $path]]}
    }
    if {$w eq ""} { puts "WARNING: bus_axil: waveform signal not found: $path" }
}

# Add signals of one scope to the waveform, as a group (or at top level if name is "").
# Each signal is {name ?radix? ?label?}; radix defaults to hex, label to the name.
proc bus_axil::wave_group {name scope signals} {
    set group ""
    if {$name ne ""} { set group [add_wave_group $name] }
    foreach sig $signals {
        set radix [expr {[llength $sig] > 1 ? [lindex $sig 1] : "hex"}]
        set label [expr {[llength $sig] > 2 ? [lindex $sig 2] : [lindex $sig 0]}]
        add_signal $group $scope/[lindex $sig 0] $radix $label
    }
}

# Replace Vivado's default waveform by the layout in waves/<test>.tcl, if there is one.
# A mistake in a layout only prints a warning, it never changes the test result.
proc bus_axil::load_waves {test} {
    variable waves_dir
    set layout [file join $waves_dir $test.tcl]
    if {![file exists $layout]} { return }
    if {[catch {
        set default [current_wave_config -quiet]
        create_wave_config $test
        source -notrace $layout
        if {$default ne ""} { close_wave_config -force $default }
        set_property needs_save false [current_wave_config]
    } err]} {
        puts "WARNING: bus_axil: waveform layout $layout: $err"
    }
}

# Create the project, run the testbench, report. Returns {PASS|FAIL message}.
proc bus_axil::run {test} {
    set proj_dir [create $test]
    puts "bus_axil: running $test (project $proj_dir)"

    set result [list FAIL "launch_simulation failed"]
    if {[catch {launch_simulation -simset sim_1 -mode behavioral} err]} {
        puts "bus_axil: launch_simulation error: $err"
        set log [file join $proj_dir $test.sim sim_1 behav xsim compile.log]
        if {[file exists $log]} { puts "bus_axil: see $log and elaborate.log next to it" }
    } else {
        set log [file join $proj_dir $test.sim sim_1 behav xsim simulate.log]
        # Vivado writes the end of simulate.log only when the simulation is closed.
        # The GUI keeps the simulation open, so there the last lines may be missing.
        if {![is_gui]} { catch {close_sim -force} }
        set result [check_log $log]
        if {[is_gui] && [string match "no PASS/FAIL line*" [lindex $result 1]]} {
            set result [list "????" "log not complete yet, see the PASS/FAIL line above in the Tcl console"]
        }
    }
    if {[is_gui] && [llength [current_sim -quiet]] > 0} { load_waves $test }
    puts "bus_axil: [lindex $result 0]  $test  ([lindex $result 1])"

    if {![is_gui]} {
        catch {close_sim -force}
        close_project
    }
    return $result
}

# Batch helper for the sim_*.tcl scripts: run one test, exit 0 on PASS, 1 on FAIL.
# In the GUI it only runs the test and leaves the waveform open.
proc bus_axil::run_and_exit {test} {
    set result [run $test]
    if {![is_gui]} {
        exit [expr {[lindex $result 0] eq "PASS" ? 0 : 1}]
    }
}
