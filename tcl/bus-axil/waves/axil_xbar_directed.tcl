# Waveform layout for tb_axil_xbar_directed, loaded by bus_axil_sim.tcl in the Vivado GUI.
#   bus_axil::wave_group <group name> <scope> { signal {signal radix} {signal radix label} ... }
# Group name "" = no group. Radix: hex if not given, "" = Vivado default (shows FSM state names).
# A signal may be a bit range: port i of a crossbar bus sits in bits [i*W +: W].
set tb  /tb_axil_xbar_directed
set dut $tb/dut

bus_axil::wave_group "" $tb {clk rstn}

# one write group and one read group per port: 2 masters (s_ signals), 3 slaves (m_ signals)
foreach {side p count} {Master s 2  Slave m 3} {
    for {set i 0} {$i < $count} {incr i} {
        set a "\[[expr {32*$i + 31}]:[expr {32*$i}]\]"
        set d "\[[expr {64*$i + 63}]:[expr {64*$i}]\]"
        set r "\[[expr {2*$i + 1}]:[expr {2*$i}]\]"
        bus_axil::wave_group "$side $i write" $tb [list \
            [list ${p}_AWVALID\[$i\] bin AWVALID] [list ${p}_AWREADY\[$i\] bin AWREADY] [list ${p}_AWADDR$a hex AWADDR] \
            [list ${p}_WVALID\[$i\]  bin WVALID]  [list ${p}_WREADY\[$i\]  bin WREADY]  [list ${p}_WDATA$d  hex WDATA] \
            [list ${p}_BVALID\[$i\]  bin BVALID]  [list ${p}_BREADY\[$i\]  bin BREADY]  [list ${p}_BRESP$r  bin BRESP]]
        bus_axil::wave_group "$side $i read" $tb [list \
            [list ${p}_ARVALID\[$i\] bin ARVALID] [list ${p}_ARREADY\[$i\] bin ARREADY] [list ${p}_ARADDR$a hex ARADDR] \
            [list ${p}_RVALID\[$i\]  bin RVALID]  [list ${p}_RREADY\[$i\]  bin RREADY]  [list ${p}_RDATA$d  hex RDATA] \
            [list ${p}_RRESP$r bin RRESP]]
    }
}

# state: 00 IDLE, 01 XFER, 11 RESP.  want/gnt: one bit per master.  busy/rr: one bit per slave
# (rr = master that was granted last).
foreach {name scope} {"Internal: write arbitration" u_wr  "Internal: read arbitration" u_rd} {
    bus_axil::wave_group $name $dut/$scope {
        {st[1:0] bin "state master 0"} {st[3:2] bin "state master 1"} {want bin} {gnt bin} {busy bin} {rr bin}
    }
}
