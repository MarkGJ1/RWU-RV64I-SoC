# -----------------------------------------------------------------------------
# bus_top_sim.tcl : test table for the bus-top simulations
#
# Not run on its own. sim_bus_top_directed.tcl sources this file and calls
#   bus_axil::run_and_exit bus_top_directed
# The procedures (create project, run xsim, PASS/FAIL, waveforms) are the ones from
# tcl/bus-axil/bus_axil_sim.tcl. This file only points them to the bus-top folders
# and test.
# -----------------------------------------------------------------------------
source [file join [file dirname [file normalize [info script]]] .. bus-axil bus_axil_sim.tcl]

namespace eval bus_axil {
    variable script_dir [file dirname [file normalize [info script]]]
    variable src_dir    [file join $repo_root src]
    variable tb_dir     [file join $repo_root tb bus-top]
    variable build_dir  [file join $repo_root build bus-top]
    variable waves_dir  [file join $script_dir waves]

    # Same entries as in bus_axil_sim.tcl; RTL file names are relative to src/ here.
    variable tests [dict create \
        bus_top_directed {
            top tb_bus_top_directed  tb directed/tb_bus_top_directed.sv
            rtl {bus-top/bus_top.sv
                 bus-axi4/axi4_master_bpi.sv bus-axi4/axi4_mem_slave_bpi.sv
                 bus-axil/axil_master_bpi.sv bus-axil/axil_slave_bpi.sv
                 bus-axil/axil_xbar.sv bus-axil/axil_skid.sv}
            sim_rtl {bus-axi4/generic_bram.sv bus-axil/bpi_regfile_stub.sv}
            generic {}  plusargs {}
        } \
    ]
}
