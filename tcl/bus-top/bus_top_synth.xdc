# Constraints for the synthesis check of bus_top on its own (synth_bus_top.tcl).
# Not for the whole chip: there, the chip top level sets the clock and the pins.

# Target clock: 100 MHz. A placeholder until the clock of the chip is fixed.
create_clock -name ACLK -period 10.000 [get_ports ACLK]

# The blocks around the bus also need part of the clock period. This leaves them 2 ns
# before our inputs and 2 ns after our outputs (a guess, change it when they exist).
set_input_delay  -clock ACLK 2.000 [get_ports -filter {DIRECTION == IN && NAME != ACLK && NAME != ARESETn}]
set_output_delay -clock ACLK 2.000 [get_ports -filter {DIRECTION == OUT}]

# Asynchronous reset. Its release has to come from the reset synchronizer of the chip.
set_false_path -from [get_ports ARESETn]
