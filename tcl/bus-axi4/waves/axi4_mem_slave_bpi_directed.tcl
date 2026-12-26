# Waveform layout for tb_axi4_mem_slave_bpi_directed, loaded in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_axi4_mem_slave_bpi_directed
set dut $tb/dut

bus_axil::wave_group ""                 $tb  {clk rstn}
bus_axil::wave_group ""                 $dut {{state ""}}
bus_axil::wave_group "AW"               $dut {AWVALID AWREADY AWID AWADDR {AWLEN unsigned} {AWSIZE unsigned} {AWBURST bin}}
bus_axil::wave_group "W"                $dut {WVALID WREADY WDATA {WSTRB bin} WLAST}
bus_axil::wave_group "B"                $dut {BVALID BREADY BID {BRESP bin}}
bus_axil::wave_group "AR"               $dut {ARVALID ARREADY ARID ARADDR {ARLEN unsigned} {ARSIZE unsigned} {ARBURST bin}}
bus_axil::wave_group "R"                $dut {RVALID RREADY RID RDATA {RRESP bin} RLAST}
bus_axil::wave_group "Memory interface" $dut {mem_en mem_we mem_addr mem_wdata {mem_wstrb bin} mem_rdata}
bus_axil::wave_group "Internal: burst"  $dut {addr {mask bin} {size unsigned} {beats unsigned} id err last wr_beat rd_beat rd_done}
bus_axil::wave_group "Internal: next values (n_)" $dut {{next ""} n_awready n_wready n_bvalid n_arready n_rvalid n_rlast}
