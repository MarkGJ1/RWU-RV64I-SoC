# Waveform layout for tb_axil_slave_bpi_directed, loaded by bus_axil_sim.tcl in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_axil_slave_bpi_directed
set dut $tb/dut

bus_axil::wave_group ""                   $tb  {clk rstn}
bus_axil::wave_group ""                   $dut {{state ""}}
bus_axil::wave_group "AW"                 $dut {AWVALID AWREADY AWADDR}
bus_axil::wave_group "W"                  $dut {WVALID WREADY WDATA {WSTRB bin}}
bus_axil::wave_group "AR"                 $dut {ARVALID ARREADY ARADDR}
bus_axil::wave_group "Register interface" $dut {reg_we reg_re reg_addr reg_wdata {reg_wstrb bin} reg_rdata reg_err}
bus_axil::wave_group "B"                  $dut {BVALID BREADY {BRESP bin}}
bus_axil::wave_group "R"                  $dut {RVALID RREADY RDATA {RRESP bin}}
bus_axil::wave_group "Internal: direction"        $dut {wr_sel is_write}
bus_axil::wave_group "Internal: next values (n_)" $dut {{next ""} n_awready n_wready n_arready n_we n_re n_bvalid n_rvalid}
