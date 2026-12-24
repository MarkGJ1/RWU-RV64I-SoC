# Waveform layout for tb_axil_master_bpi_directed, loaded by bus_axil_sim.tcl in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_axil_master_bpi_directed
set dut $tb/dut

bus_axil::wave_group ""                 $tb  {clk rstn}
bus_axil::wave_group ""                 $dut {{state ""}}
bus_axil::wave_group "Command from CPU" $dut {cmd_valid cmd_ready cmd_we cmd_addr cmd_wdata {cmd_wstrb bin}}
bus_axil::wave_group "AW"               $dut {AWVALID AWREADY AWADDR}
bus_axil::wave_group "W"                $dut {WVALID WREADY WDATA {WSTRB bin}}
bus_axil::wave_group "B"                $dut {BVALID BREADY {BRESP bin}}
bus_axil::wave_group "AR"               $dut {ARVALID ARREADY ARADDR}
bus_axil::wave_group "R"                $dut {RVALID RREADY RDATA {RRESP bin}}
bus_axil::wave_group "Response to CPU"  $dut {rsp_valid rsp_err rsp_rdata}
bus_axil::wave_group "Internal: stored command"        $dut {is_write addr_q wdata_q {wstrb_q bin}}
bus_axil::wave_group "Internal: next values (n_)"      $dut {{next ""} n_cmd_ready n_awvalid n_wvalid n_arvalid n_bready n_rready n_rsp_valid}
