# Create a Vivado project for the axil_slave_bpi test and run it in xsim.
#   batch: vivado -mode batch -source tcl/bus-axil/sim_axil_slave_bpi.tcl
#   GUI  : Tools > Run Tcl Script... (or "source" in the Tcl console)
# Project: build/bus-axil/axil_slave_bpi/. See README.md in this folder.
source [file join [file dirname [file normalize [info script]]] bus_axil_sim.tcl]
bus_axil::run_and_exit axil_slave_bpi
