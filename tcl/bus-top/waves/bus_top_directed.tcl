# Waveform layout for tb_bus_top_directed, loaded in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_bus_top_directed
set dut $tb/dut

bus_axil::wave_group ""                            $tb  {clk rstn}
bus_axil::wave_group "Fetch: I-mem commands"       $dut {fetch_mem_cmd_valid fetch_mem_cmd_ready fetch_mem_cmd_addr {fetch_mem_cmd_len unsigned} fetch_mem_rd_valid fetch_mem_rd_ready fetch_mem_rd_data fetch_mem_rd_last fetch_mem_rsp_valid fetch_mem_rsp_err}
bus_axil::wave_group "QSPI: I-mem commands"        $dut {qspi_mem_cmd_valid qspi_mem_cmd_ready qspi_mem_cmd_addr {qspi_mem_cmd_len unsigned} qspi_mem_wr_valid qspi_mem_wr_ready qspi_mem_wr_data qspi_mem_rsp_valid qspi_mem_rsp_err}
bus_axil::wave_group "AXI4 bus to I-mem"           $dut {im_AWVALID im_AWREADY im_AWADDR {im_AWLEN unsigned} im_WVALID im_WREADY im_WDATA im_WLAST im_BVALID im_BREADY {im_BRESP bin} im_ARVALID im_ARREADY im_ARADDR {im_ARLEN unsigned} im_RVALID im_RREADY im_RDATA im_RLAST {im_RRESP bin}}
bus_axil::wave_group "I-mem port"                  $dut {imem_en imem_we imem_addr imem_wdata imem_rdata}
bus_axil::wave_group "Load/store: D-mem commands"  $dut {ls_mem_cmd_valid ls_mem_cmd_ready ls_mem_cmd_we ls_mem_cmd_addr {ls_mem_cmd_len unsigned} ls_mem_wr_valid ls_mem_wr_ready ls_mem_wr_data ls_mem_rd_valid ls_mem_rd_ready ls_mem_rd_data ls_mem_rsp_valid ls_mem_rsp_err}
bus_axil::wave_group "D-mem port"                  $dut {dmem_en dmem_we dmem_addr dmem_wdata dmem_rdata}
bus_axil::wave_group "Fetch: peripheral bus"       $dut {fetch_lite_cmd_valid fetch_lite_cmd_ready fetch_lite_cmd_addr fetch_lite_rsp_valid fetch_lite_rsp_rdata fetch_lite_rsp_err}
bus_axil::wave_group "Load/store: peripheral bus"  $dut {ls_lite_cmd_valid ls_lite_cmd_ready ls_lite_cmd_we ls_lite_cmd_addr ls_lite_cmd_wdata ls_lite_rsp_valid ls_lite_rsp_rdata ls_lite_rsp_err}
bus_axil::wave_group "Peripherals"                 $dut {{periph_we bin} {periph_re bin} periph_addr periph_wdata periph_rdata {periph_err bin}}
bus_axil::wave_group "FSM states"                  $dut {{u_fetch_mem_master/state "" fetch_mem} {u_qspi_mem_master/state "" qspi_mem} {u_imem_slave/state "" imem_slave} {u_ls_mem_master/state "" ls_mem} {u_dmem_slave/state "" dmem_slave} {u_fetch_lite_master/state "" fetch_lite} {u_ls_lite_master/state "" ls_lite}}
