# Waveform layout for tb_axi4_master_bpi_directed, loaded in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_axi4_master_bpi_directed
set dut $tb/dut

bus_axil::wave_group ""                      $tb  {clk rstn}
bus_axil::wave_group ""                      $dut {{state ""}}
bus_axil::wave_group "Command from user"     $dut {cmd_valid cmd_ready cmd_we cmd_addr {cmd_len unsigned} {cmd_size unsigned} {cmd_burst bin}}
bus_axil::wave_group "Write data from user"  $dut {wr_valid wr_ready wr_data {wr_strb bin}}
bus_axil::wave_group "AW"                    $dut {AWVALID AWREADY AWID AWADDR {AWLEN unsigned} {AWSIZE unsigned} {AWBURST bin}}
bus_axil::wave_group "W"                     $dut {WVALID WREADY WDATA {WSTRB bin} WLAST}
bus_axil::wave_group "B"                     $dut {BVALID BREADY BID {BRESP bin}}
bus_axil::wave_group "AR"                    $dut {ARVALID ARREADY ARID ARADDR {ARLEN unsigned} {ARSIZE unsigned} {ARBURST bin}}
bus_axil::wave_group "R"                     $dut {RVALID RREADY RID RDATA {RRESP bin} RLAST}
bus_axil::wave_group "Read data to user"     $dut {rd_valid rd_ready rd_data rd_err rd_last}
bus_axil::wave_group "Result to user"        $dut {rsp_valid rsp_err}
bus_axil::wave_group "Internal: command"     $dut {is_write addr {left unsigned} {size unsigned} {burst bin} err}
bus_axil::wave_group "Internal: burst"       $dut {{to_page_end unsigned} {max_len unsigned} {calc_len unsigned} fits {len unsigned} {beats unsigned} more last wr_open rd_open wr_done rd_done addr_nxt}
bus_axil::wave_group "Internal: next values (n_)" $dut {{next ""} n_cmd_ready n_awvalid n_wr_open n_wvalid n_bready n_arvalid n_rd_open n_rsp_valid}
