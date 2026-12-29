# -----------------------------------------------------------------------------
# bus_axi4_sim.tcl : test table for the bus-axi4 (full AXI4) simulations
#
# Not run on its own. The sim_*.tcl scripts next to it source this file and call
#   bus_axil::run_and_exit <test>
# The procedures (create project, run xsim, PASS/FAIL, waveforms) are the ones from
# tcl/bus-axil/bus_axil_sim.tcl. This file only points them to the bus-axi4 folders
# and tests. Every sim_*.tcl sources its own table first, so scripts of both
# folders can be used in the same Vivado session.
# -----------------------------------------------------------------------------
source [file join [file dirname [file normalize [info script]]] .. bus-axil bus_axil_sim.tcl]

namespace eval bus_axil {
    variable script_dir [file dirname [file normalize [info script]]]
    variable src_dir    [file join $repo_root src bus-axi4]
    variable tb_dir     [file join $repo_root tb bus-axi4]
    variable build_dir  [file join $repo_root build bus-axi4]
    variable waves_dir  [file join $script_dir waves]

    # Same entries as in bus_axil_sim.tcl; file names relative to the folders above.
    variable tests [dict create \
        axi4_mem_slave_bpi_directed {
            top tb_axi4_mem_slave_bpi_directed  tb directed/tb_axi4_mem_slave_bpi_directed.sv
            rtl {axi4_mem_slave_bpi.sv}  sim_rtl {generic_bram.sv}
            generic {}  plusargs {}
        } \
        axi4_mem_slave_bpi {
            top tb_axi4_mem_slave_bpi  tb regression/tb_axi4_mem_slave_bpi.sv
            rtl {axi4_mem_slave_bpi.sv}  sim_rtl {generic_bram.sv}
            generic {}  plusargs {SEED=1 NUM=1500}
        } \
        axi4_master_bpi_directed {
            top tb_axi4_master_bpi_directed  tb directed/tb_axi4_master_bpi_directed.sv
            rtl {axi4_master_bpi.sv axi4_mem_slave_bpi.sv}  sim_rtl {generic_bram.sv}
            generic {}  plusargs {}
        } \
        axi4_master_bpi {
            top tb_axi4_master_bpi  tb regression/tb_axi4_master_bpi.sv
            rtl {axi4_master_bpi.sv axi4_mem_slave_bpi.sv}  sim_rtl {generic_bram.sv}
            generic {}  plusargs {SEED=1 NUM=3000}
        } \
    ]
}
