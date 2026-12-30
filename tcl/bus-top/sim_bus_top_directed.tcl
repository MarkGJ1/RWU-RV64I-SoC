# Create a Vivado project for the bus_top_directed test and run it in xsim.
#   batch: vivado -mode batch -source tcl/bus-top/sim_bus_top_directed.tcl
#   GUI  : Tools > Run Tcl Script... (or "source" in the Tcl console)
# Project: build/bus-top/bus_top_directed/. See README.md in this folder.
source [file join [file dirname [file normalize [info script]]] bus_top_sim.tcl]
bus_axil::run_and_exit bus_top_directed
