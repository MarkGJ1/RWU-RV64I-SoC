# Create a Vivado project for the axil_skid_reg0 test and run it in xsim.
#   batch: vivado -mode batch -source tcl/bus-axil/sim_axil_skid_reg0.tcl
#   GUI  : Tools > Run Tcl Script... (or "source" in the Tcl console)
# Project: build/bus-axil/axil_skid_reg0/. See README.md in this folder.
source [file join [file dirname [file normalize [info script]]] bus_axil_sim.tcl]
bus_axil::run_and_exit axil_skid_reg0
