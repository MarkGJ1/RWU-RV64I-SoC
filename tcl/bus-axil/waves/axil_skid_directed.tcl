# Waveform layout for tb_axil_skid_directed, loaded by bus_axil_sim.tcl in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
set tb  /tb_axil_skid_directed
set dut $tb/dut

bus_axil::wave_group ""              $tb  {clk rstn}
bus_axil::wave_group "Input side"    $dut {in_valid in_ready in_data}
bus_axil::wave_group "Output side (= output register)" $dut {out_valid out_ready out_data}
# signals inside the generate block g_skid: xsim names them "\g_skid.<name> " (with the space)
bus_axil::wave_group "Skid register" $dut {{"\\g_skid.skid_valid " bin skid_valid} {"\\g_skid.skid_data " hex skid_data}}
