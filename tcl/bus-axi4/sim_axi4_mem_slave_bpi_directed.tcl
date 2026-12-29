# Create a Vivado project for the axi4_mem_slave_bpi_directed test and run it in xsim.
#   batch: vivado -mode batch -source tcl/bus-axi4/sim_axi4_mem_slave_bpi_directed.tcl
#   GUI  : Tools > Run Tcl Script... (or "source" in the Tcl console)
# Project: build/bus-axi4/axi4_mem_slave_bpi_directed/. See README.md in this folder.
source [file join [file dirname [file normalize [info script]]] bus_axi4_sim.tcl]
bus_axil::run_and_exit axi4_mem_slave_bpi_directed
