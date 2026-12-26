`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axi4_master_bpi_directed.sv : directed testbench for axi4_master_bpi
//
// Files:  axi4_master_bpi.sv  axi4_mem_slave_bpi.sv  generic_bram.sv
//         tb_axi4_master_bpi_directed.sv
// Top:    tb_axi4_master_bpi_directed      (in Vivado: type "run all" in the Tcl console)
//
//   testbench --cmd/wr/rd/rsp--> axi4_master_bpi (DUT) --AXI4--> stall gates
//             (+ W buffer) --AXI4--> axi4_mem_slave_bpi --mem_*--> generic_bram
//
// The testbench plays the user logic. The slave side is our own memory slave BPI
// with 16 KiB (four 4 KiB pages) at BASE = 0x1000_0000. Addresses outside
// 0x1000_0000..0x1000_3FFF answer SLVERR. One stall gate per channel can delay
// every handshake, so the slave can be made slow. Our slave always takes the
// address before the data. AXI also allows the other order, so a small W buffer can
// be switched on that takes the data first (knob data_first).
//
// How it works: two tasks, do_write() and do_read(), run one command each.
// Signals are driven and sampled on the FALLING clock edge, the DUT changes on the
// rising edge, so the testbench and the DUT never race. A handshake seen at a
// falling edge (valid and ready both high) completes at the next rising edge.
//
// What is checked:
//   - every read beat against a reference memory (ref_mem), whose beat addresses
//     come from the formulas of the AXI spec (IHI0022H, A3.4.1)
//   - rd_err, rd_last, the number of beats, rsp_err, and exactly one rsp_valid
//   - the bursts on the bus: a monitor records address and length of each one, and
//     check_burst() compares them with values worked out by hand
//   - the AXI rules, all the time: payload stable while VALID waits, no burst
//     crosses 4 KB, WLAST on exactly the last beat, one burst open at a time
//
// Knobs (module variables, set before a call, cleared by knobs_default):
//   aw_stall w_stall b_stall ar_stall r_stall   the slave side makes every handshake
//                                               of that channel wait this many cycles
//   data_first  1 = the slave side takes write data before it has the address
//               (use with aw_stall; up to 16 beats)
//   wr_gap   idle cycles of the user between write data items
//   rd_gap   cycles rd_ready stays low before every read data item
//
// Every command prints one line; the last line says PASS or FAIL.
//
// Run (Verilator 5):
//   $ verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
//       tb_axi4_master_bpi_directed.sv axi4_master_bpi.sv axi4_mem_slave_bpi.sv \
//       generic_bram.sv --top-module tb_axi4_master_bpi_directed
//   $ ./obj_dir/Vtb_axi4_master_bpi_directed        (+VCD writes tb.vcd)
// -----------------------------------------------------------------------------

// Holds a handshake back for 'stall' cycles after VALID rises, then lets it through.
module tb_stall_gate (
    input  logic clk, rstn,
    input  int   stall,
    input  logic valid_in,  output logic ready_in,      // from / to the sender
    output logic valid_out, input  logic ready_out      // to / from the receiver
);
    int   cnt;
    logic open;
    assign open      = (cnt >= stall);
    assign valid_out = valid_in  && open;
    assign ready_in  = ready_out && open;
    always_ff @(posedge clk)
        if (!rstn || (valid_in && ready_in)) cnt <= 0;
        else if (valid_in && !open)          cnt <= cnt + 1;
endmodule

// Buffer in the W channel. enable = 1: takes up to 16 beats without waiting for the
// receiver, so data can be accepted before the address. enable = 0: just wires.
// Change enable only while the bus is idle.
module tb_w_buffer #(parameter int W = 73) (
    input  logic clk, rstn,
    input  logic enable,
    input  logic valid_in,  output logic ready_in,  input  logic [W-1:0] data_in,
    output logic valid_out, input  logic ready_out, output logic [W-1:0] data_out
);
    logic [W-1:0] mem [0:15];
    logic [4:0]   wp, rp;                               // one extra bit: full / empty
    logic         empty, full;
    assign empty     = (wp == rp);
    assign full      = (wp[3:0] == rp[3:0]) && (wp[4] != rp[4]);
    assign ready_in  = enable ? !full        : ready_out;
    assign valid_out = enable ? !empty       : valid_in;
    assign data_out  = enable ? mem[rp[3:0]] : data_in;
    always_ff @(posedge clk)
        if (!rstn) begin wp <= '0; rp <= '0; end
        else if (enable) begin
            if (valid_in  && ready_in)  begin mem[wp[3:0]] <= data_in; wp <= wp + 1'b1; end
            if (valid_out && ready_out) rp <= rp + 1'b1;
        end
endmodule

module tb_axi4_master_bpi_directed;

    // ---------------------------------------------------------------- parameters
    localparam int            DW         = 64;
    localparam int            AW         = 32;
    localparam int            IW         = 4;
    localparam int            LW         = 16;                 // width of cmd_len
    localparam int            MEM_ADDR_W = 14;                 // 16 KiB
    localparam logic [AW-1:0] BASE       = 32'h1000_0000;
    localparam int            NB         = DW/8;               // bytes per word
    localparam int            LANE_W     = $clog2(NB);
    localparam int            MEM_WORDS  = 2**MEM_ADDR_W / NB;

    // not the defaults, to see that the parameters reach the bus
    localparam logic [IW-1:0] ID    = 4'h5;
    localparam logic [2:0]    PROT  = 3'b100;
    localparam logic [3:0]    CACHE = 4'b0011;

    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;
    localparam logic       OK    = 1'b0,  ERR  = 1'b1;         // expected rsp_err

    // ---------------------------------------------------------------- clock, reset
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    int cyc = 0;                                  // rising edges since time 0
    always @(posedge clk) cyc <= cyc + 1;

    // ---------------------------------------------------------------- user side
    logic            cmd_valid = 0, cmd_we = 0, wr_valid = 0, rd_ready = 0;
    logic [AW-1:0]   cmd_addr  = '0;
    logic [LW-1:0]   cmd_len   = '0;
    logic [2:0]      cmd_size  = '0;
    logic [1:0]      cmd_burst = INCR;
    logic [DW-1:0]   wr_data   = '0;
    logic [NB-1:0]   wr_strb   = '0;
    logic            cmd_ready, wr_ready, rd_valid, rd_err, rd_last, rsp_valid, rsp_err;
    logic [DW-1:0]   rd_data;

    // ---------------------------------------------------------------- AXI4 bus (at the DUT)
    logic            AWVALID, AWREADY, WVALID, WREADY, WLAST, BVALID, BREADY;
    logic            ARVALID, ARREADY, RVALID, RREADY, RLAST, AWLOCK, ARLOCK;
    logic [IW-1:0]   AWID, BID, ARID, RID;
    logic [AW-1:0]   AWADDR, ARADDR;
    logic [7:0]      AWLEN, ARLEN;
    logic [2:0]      AWSIZE, ARSIZE, AWPROT, ARPROT;
    logic [1:0]      AWBURST, ARBURST, BRESP, RRESP;
    logic [3:0]      AWCACHE, ARCACHE, AWQOS, ARQOS, AWREGION, ARREGION;
    logic [DW-1:0]   WDATA, RDATA;
    logic [NB-1:0]   WSTRB;

    axi4_master_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .LEN_W(LW), .AXI_ID(ID), .PROT(PROT), .CACHE(CACHE)
    ) dut (
        .ACLK(clk), .ARESETn(rstn),
        .cmd_valid, .cmd_ready, .cmd_we, .cmd_addr, .cmd_len, .cmd_size, .cmd_burst,
        .wr_valid, .wr_ready, .wr_data, .wr_strb,
        .rd_valid, .rd_ready, .rd_data, .rd_err, .rd_last,
        .rsp_valid, .rsp_err,
        .AWVALID, .AWREADY, .AWID, .AWADDR, .AWLEN, .AWSIZE, .AWBURST,
        .AWLOCK, .AWCACHE, .AWPROT, .AWQOS, .AWREGION,
        .WVALID, .WREADY, .WDATA, .WSTRB, .WLAST,
        .BVALID, .BREADY, .BID, .BRESP,
        .ARVALID, .ARREADY, .ARID, .ARADDR, .ARLEN, .ARSIZE, .ARBURST,
        .ARLOCK, .ARCACHE, .ARPROT, .ARQOS, .ARREGION,
        .RVALID, .RREADY, .RID, .RDATA, .RRESP, .RLAST
    );

    // ---------------------------------------------------------------- stall gates, slave, memory
    int aw_stall = 0, w_stall = 0, b_stall = 0, ar_stall = 0, r_stall = 0;
    int wr_gap = 0, rd_gap = 0;
    logic data_first = 0;

    // handshake signals at the slave (s_); the payloads are connected directly
    logic s_AWVALID, s_AWREADY, s_WVALID, s_WREADY, s_BVALID, s_BREADY;
    logic s_ARVALID, s_ARREADY, s_RVALID, s_RREADY;
    // W channel between its stall gate and the W buffer (b_), and W payload at the slave
    logic b_WVALID, b_WREADY, s_WLAST;
    logic [DW-1:0] s_WDATA;
    logic [NB-1:0] s_WSTRB;

    tb_stall_gate g_aw (.clk, .rstn, .stall(aw_stall), .valid_in(AWVALID),  .ready_in(AWREADY),  .valid_out(s_AWVALID), .ready_out(s_AWREADY));
    tb_stall_gate g_w  (.clk, .rstn, .stall(w_stall),  .valid_in(WVALID),   .ready_in(WREADY),   .valid_out(b_WVALID),  .ready_out(b_WREADY));
    tb_stall_gate g_b  (.clk, .rstn, .stall(b_stall),  .valid_in(s_BVALID), .ready_in(s_BREADY), .valid_out(BVALID),    .ready_out(BREADY));
    tb_stall_gate g_ar (.clk, .rstn, .stall(ar_stall), .valid_in(ARVALID),  .ready_in(ARREADY),  .valid_out(s_ARVALID), .ready_out(s_ARREADY));
    tb_stall_gate g_r  (.clk, .rstn, .stall(r_stall),  .valid_in(s_RVALID), .ready_in(s_RREADY), .valid_out(RVALID),    .ready_out(RREADY));

    tb_w_buffer #(.W(DW + NB + 1)) u_wbuf (
        .clk, .rstn, .enable(data_first),
        .valid_in (b_WVALID), .ready_in (b_WREADY), .data_in ({WDATA, WSTRB, WLAST}),
        .valid_out(s_WVALID), .ready_out(s_WREADY), .data_out({s_WDATA, s_WSTRB, s_WLAST})
    );

    logic                         mem_en, mem_we;
    logic [MEM_ADDR_W-LANE_W-1:0] mem_addr;
    logic [DW-1:0]                mem_wdata, mem_rdata;
    logic [NB-1:0]                mem_wstrb;

    axi4_mem_slave_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .MEM_ADDR_W(MEM_ADDR_W), .BASE_ADDR(BASE)
    ) u_slave (
        .ACLK(clk), .ARESETn(rstn),
        .AWVALID(s_AWVALID), .AWREADY(s_AWREADY), .AWID, .AWADDR, .AWLEN, .AWSIZE, .AWBURST,
        .AWLOCK, .AWCACHE, .AWPROT, .AWQOS, .AWREGION,
        .WVALID(s_WVALID), .WREADY(s_WREADY), .WDATA(s_WDATA), .WSTRB(s_WSTRB), .WLAST(s_WLAST),
        .BVALID(s_BVALID), .BREADY(s_BREADY), .BID, .BRESP,
        .ARVALID(s_ARVALID), .ARREADY(s_ARREADY), .ARID, .ARADDR, .ARLEN, .ARSIZE, .ARBURST,
        .ARLOCK, .ARCACHE, .ARPROT, .ARQOS, .ARREGION,
        .RVALID(s_RVALID), .RREADY(s_RREADY), .RID, .RDATA, .RRESP, .RLAST,
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    generic_bram #(.DATA_W(DW), .MEM_ADDR_W(MEM_ADDR_W)) u_mem (
        .ACLK(clk),
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    initial if ($test$plusargs("VCD")) begin
        $dumpfile("tb.vcd");
        $dumpvars(0, tb_axi4_master_bpi_directed);
    end

    // ---------------------------------------------------------------- bookkeeping
    int errors = 0;
    int checks = 0;

    task automatic fail(input string msg);
        errors++;
        $display("  ERROR @%0t: %s", $time, msg);
    endtask

    task automatic check_true(input logic cond, input string what);
        checks++;
        if (cond === 1'b1) $display("ok   %s", what);
        else begin errors++; $display("FAIL %s", what); end
    endtask

    task automatic knobs_default();
        aw_stall = 0; w_stall = 0; b_stall = 0; ar_stall = 0; r_stall = 0;
        wr_gap = 0; rd_gap = 0; data_first = 0;
    endtask

    // ---------------------------------------------------------------- reference model
    logic [DW-1:0] ref_mem [0:MEM_WORDS-1];

    function automatic logic in_range(input logic [AW-1:0] a);
        return (a >> MEM_ADDR_W) == (BASE >> MEM_ADDR_W);
    endfunction

    function automatic int word_of(input logic [AW-1:0] a);
        return int'(a[MEM_ADDR_W-1:LANE_W]);
    endfunction

    // Address of beat n of a command (IHI0022H A3.4.1)
    function automatic logic [AW-1:0] beat_addr(input logic [AW-1:0] start, input int beats,
                                                input int size, input logic [1:0] burst, input int n);
        logic [AW-1:0] nbytes, total, lower, a;
        nbytes = AW'(1) << size;
        case (burst)
            FIXED:   return start;
            WRAP: begin
                total = nbytes * AW'(beats);
                lower = (start / total) * total;
                a     = start + AW'(n) * nbytes;
                if (a >= lower + total) a = a - total;
                return a;
            end
            default: return (n == 0) ? start : (start / nbytes) * nbytes + AW'(n) * nbytes;
        endcase
    endfunction

    // Byte lanes that carry data for one beat at address a
    function automatic logic [NB-1:0] beat_lanes(input logic [AW-1:0] a, input int size);
        logic [NB-1:0] s;
        int nbytes, lo, hi;
        nbytes = 1 << size;
        lo = int'(a[LANE_W-1:0]);
        hi = (lo / nbytes) * nbytes + nbytes - 1;
        s = '0;
        for (int i = 0; i < NB; i++) if (i >= lo && i <= hi) s[i] = 1'b1;
        return s;
    endfunction

    // write data of beat n: different in every beat and every command
    function automatic logic [DW-1:0] beat_data(input logic [31:0] seed, input int n);
        return {seed ^ 32'(n), ~seed + 32'(n * 32'h0101_0101)};
    endfunction

    function automatic string burst_name(input logic [1:0] b);
        case (b) FIXED: return "FIXED"; INCR: return "INCR "; WRAP: return "WRAP "; default: return "RSVD "; endcase
    endfunction

    // (no "c ? str : str" in string arguments: it crashes xsim 2024.1)
    function automatic string err_name(input logic e);
        if (e) return "error";
        else   return "okay";
    endfunction

    // The real memory must hold exactly what the reference model holds
    task automatic check_memory();
        int bad = 0;
        for (int i = 0; i < MEM_WORDS; i++) if (u_mem.ram[i] !== ref_mem[i]) bad++;
        check_true(bad == 0, "memory contents equal the reference model");
    endtask

    // ---------------------------------------------------------------- bus monitor
    // Runs on the rising edge, when all signals still hold the values of the ending cycle.
    localparam int MAX_REC = 64;
    logic [AW-1:0] rec_addr [0:MAX_REC-1];        // bursts since the last command started
    int            rec_beats [0:MAX_REC-1];
    int            rec_n = 0;
    int            rsp_n = 0;                     // rsp_valid pulses since then

    logic                  aw_wait = 0, w_wait = 0, ar_wait = 0;
    logic [AW+13-1:0]      aw_q, ar_q;            // {ADDR, LEN, SIZE, BURST}
    logic [DW+NB:0]        w_q;                   // {DATA, STRB, LAST}
    int                    open_bursts = 0;       // address accepted, response not finished
    int                    w_cnt = 0;             // W beats sent in the current write burst

    task automatic record_burst(input logic [AW-1:0] addr, input logic [7:0] len, input logic [2:0] size,
                                input logic [1:0] burst, input logic [IW-1:0] id, input logic [2:0] prot,
                                input logic [3:0] cache, input logic [8:0] zeros);
        logic [AW-1:0] first, last;
        first = (addr >> size) << size;
        last  = first + ((AW'(len) + 1) << size) - 1;
        if (burst == INCR && first[AW-1:12] != last[AW-1:12])
            fail($sformatf("burst @%h with %0d beats crosses a 4 KB boundary", addr, len + 1));
        if (burst == FIXED && len > 15) fail("FIXED burst longer than 16 beats");
        if (id !== ID || prot !== PROT || cache !== CACHE) fail("AxID, AxPROT or AxCACHE differs from its parameter");
        if (zeros !== '0) fail("AxLOCK, AxQOS or AxREGION is not 0");
        if (open_bursts != 0) fail("new burst before the previous one finished");
        if (rec_n < MAX_REC) begin rec_addr[rec_n] = addr; rec_beats[rec_n] = int'(len) + 1; end
        rec_n++;
        open_bursts++;
    endtask

    always @(posedge clk) begin
        if (!rstn) begin
            aw_wait = 0; w_wait = 0; ar_wait = 0; open_bursts = 0; w_cnt = 0;
        end else begin
            if ($isunknown({AWVALID, WVALID, BREADY, ARVALID, RREADY, cmd_ready, wr_ready, rd_valid, rsp_valid}))
                fail("X on a handshake output");
            if (aw_wait && !(AWVALID && {AWADDR, AWLEN, AWSIZE, AWBURST} === aw_q))
                fail("AW channel changed while AWVALID waited for AWREADY");
            if (ar_wait && !(ARVALID && {ARADDR, ARLEN, ARSIZE, ARBURST} === ar_q))
                fail("AR channel changed while ARVALID waited for ARREADY");
            if (w_wait && !(WVALID && {WDATA, WSTRB, WLAST} === w_q))
                fail("W channel changed while WVALID waited for WREADY");
            if (AWVALID && AWREADY)
                record_burst(AWADDR, AWLEN, AWSIZE, AWBURST, AWID, AWPROT, AWCACHE, {AWLOCK, AWQOS, AWREGION});
            if (ARVALID && ARREADY)
                record_burst(ARADDR, ARLEN, ARSIZE, ARBURST, ARID, ARPROT, ARCACHE, {ARLOCK, ARQOS, ARREGION});
            if (WVALID && WLAST !== (w_cnt == int'(AWLEN)))
                fail($sformatf("W beat %0d of %0d: WLAST = %b", w_cnt, int'(AWLEN) + 1, WLAST));
            if (WVALID && WREADY) w_cnt++;
            if (BVALID && BREADY) begin w_cnt = 0; open_bursts--; end
            if (RVALID && RREADY && RLAST) open_bursts--;
            if (rsp_valid) rsp_n++;
            aw_wait = AWVALID && !AWREADY;  aw_q = {AWADDR, AWLEN, AWSIZE, AWBURST};
            ar_wait = ARVALID && !ARREADY;  ar_q = {ARADDR, ARLEN, ARSIZE, ARBURST};
            w_wait  = WVALID  && !WREADY;   w_q  = {WDATA, WSTRB, WLAST};
        end
    end

    // Burst number i of the last command, compared with values worked out by hand
    task automatic check_burst(input int i, input logic [AW-1:0] addr, input int beats);
        checks++;
        if (i < rec_n && rec_addr[i] === addr && rec_beats[i] == beats)
            $display("ok     burst %0d: %0d beats @%h", i, beats, addr);
        else begin
            errors++;
            $display("FAIL   burst %0d: %0d beats @%h, expected %0d beats @%h (%0d bursts seen)",
                     i, rec_beats[i], rec_addr[i], beats, addr, rec_n);
        end
    endtask

    // ---------------------------------------------------------------- user-side tasks
    int cmd_cyc, rsp_cyc;                         // cycle of the command handshake / of rsp_valid

    task automatic send_cmd(input logic we, input logic [AW-1:0] addr, input int beats,
                            input int size, input logic [1:0] burst);
        cmd_valid = 1; cmd_we = we; cmd_addr = addr; cmd_len = LW'(beats - 1);
        cmd_size = 3'(size); cmd_burst = burst;
        while (!cmd_ready) @(negedge clk);
        rec_n = 0; rsp_n = 0; cmd_cyc = cyc;
        @(negedge clk);                                    // handshake happened
        cmd_valid = 0; cmd_addr = '1; cmd_len = '1;        // the DUT must have stored the command
    endtask

    // Send n_items write data items. Strobes = byte lanes of the beat AND strb_mask.
    task automatic send_data(input logic [AW-1:0] addr, input int beats, input int size,
                             input logic [1:0] burst, input logic [31:0] seed,
                             input logic [NB-1:0] strb_mask, input int n_items);
        logic [AW-1:0] a;
        for (int n = 0; n < n_items; n++) begin
            repeat (wr_gap) @(negedge clk);
            a = beat_addr(addr, beats, size, burst, n);
            wr_valid = 1; wr_data = beat_data(seed, n); wr_strb = beat_lanes(a, size) & strb_mask;
            while (!wr_ready) @(negedge clk);
            if (in_range(a))
                for (int i = 0; i < NB; i++)
                    if (wr_strb[i]) ref_mem[word_of(a)][8*i +: 8] = wr_data[8*i +: 8];
            @(negedge clk);                                // handshake happened
            wr_valid = 0; wr_data = '1; wr_strb = '1;
        end
    endtask

    // Take all read data items and check them.
    task automatic take_data(input logic [AW-1:0] addr, input int beats, input int size,
                             input logic [1:0] burst, output int bad);
        logic [AW-1:0] a;
        bad = 0;
        for (int n = 0; n < beats; n++) begin
            repeat (rd_gap) @(negedge clk);
            rd_ready = 1;
            while (!rd_valid) @(negedge clk);
            a = beat_addr(addr, beats, size, burst, n);
            if (rd_last !== (n == beats - 1)) begin
                bad++; fail($sformatf("beat %0d of %0d: rd_last = %b", n, beats, rd_last));
            end
            if (rd_err !== !in_range(a)) begin
                bad++; fail($sformatf("beat %0d @%h: rd_err = %b", n, a, rd_err));
            end
            if (in_range(a) && rd_data !== ref_mem[word_of(a)]) begin
                bad++; fail($sformatf("beat %0d @%h: rd_data %h, expected %h", n, a, rd_data, ref_mem[word_of(a)]));
            end
            @(negedge clk);                                // handshake happened
            rd_ready = 0;
        end
    endtask

    // Wait for the result pulse; it must be exactly one cycle long.
    task automatic wait_rsp(output logic err);
        while (!rsp_valid) @(negedge clk);
        err = rsp_err; rsp_cyc = cyc;
        @(negedge clk);
        if (rsp_valid) fail("rsp_valid longer than one cycle");
    endtask

    task automatic report(input string what, input logic [AW-1:0] addr, input int beats, input int size,
                          input logic [1:0] burst, input int bad, input logic err, input logic exp);
        checks++;
        if (bad == 0 && err === exp && rsp_n == 1)
            $display("ok   %s %s %0d beats x %0dB @%h -> %0d burst(s), %s", what, burst_name(burst),
                     beats, 1 << size, addr, rec_n, err_name(exp));
        else begin
            errors++;
            $display("FAIL %s %s %0d beats x %0dB @%h: %0d bad beats, rsp_err %b (expected %b), %0d results",
                     what, burst_name(burst), beats, 1 << size, addr, bad, err, exp, rsp_n);
        end
    endtask

    task automatic do_write(input logic [AW-1:0] addr, input int beats, input int size,
                            input logic [1:0] burst, input logic [31:0] seed,
                            input logic [NB-1:0] strb_mask, input logic exp);
        logic err;
        fork
            send_cmd (1'b1, addr, beats, size, burst);
            send_data(addr, beats, size, burst, seed, strb_mask, beats);
        join
        wait_rsp(err);
        report("write", addr, beats, size, burst, 0, err, exp);
    endtask

    task automatic do_read(input logic [AW-1:0] addr, input int beats, input int size,
                           input logic [1:0] burst, input logic exp);
        logic err; int bad;
        fork
            send_cmd (1'b0, addr, beats, size, burst);
            take_data(addr, beats, size, burst, bad);
        join
        wait_rsp(err);
        report("read ", addr, beats, size, burst, bad, err, exp);
    endtask

    // Cycles from the command handshake to rsp_valid, nothing stalled, one burst:
    // N + 2 in our slave BPI (see its header) plus CALC and DONE in the master.
    task automatic check_latency(input int beats);
        int wc, rc;
        do_write(BASE + 32'h0300, beats, 3, INCR, 32'h7A7E_0000 + 32'(beats), '1, OK);
        wc = rsp_cyc - cmd_cyc;
        do_read (BASE + 32'h0300, beats, 3, INCR, OK);
        rc = rsp_cyc - cmd_cyc;
        $display("     %0d beats: write %0d cycles, read %0d cycles", beats, wc, rc);
        check_true(wc == beats + 4 && rc == beats + 4, "N + 4 cycles each");
    endtask

    task automatic pulse_reset(input string what);
        rstn = 0;
        cmd_valid = 0; wr_valid = 0; rd_ready = 0;
        repeat (2) @(negedge clk);
        check_true(!AWVALID && !WVALID && !BREADY && !ARVALID && !RREADY && !cmd_ready && !wr_ready
                   && !rd_valid && !rsp_valid, what);
        rstn = 1;
        @(negedge clk);
        knobs_default();
    endtask

    // ---------------------------------------------------------------- test sequence
    initial begin
        $display("tb_axi4_master_bpi_directed: 16 KiB at %h, 64-bit data", BASE);
        repeat (3) @(negedge clk);

        $display("--- 1. reset");
        rd_ready = 1; wr_valid = 1;                       // must not leak through
        pulse_reset("all handshake outputs low in reset");
        repeat (2) @(negedge clk);
        check_true(cmd_ready && !AWVALID && !WVALID && !ARVALID && !rsp_valid, "idle after reset: only cmd_ready high");

        $display("--- 2. fill the whole memory with ONE command, read it back");
        do_write(BASE, 2048, 3, INCR, 32'hF111_0000, '1, OK);
        check_true(rec_n == 8, "2048 beats = 8 bursts of 256");
        check_burst(0, BASE,            256);
        check_burst(1, BASE + 32'h0800, 256);
        check_burst(7, BASE + 32'h3800, 256);
        check_memory();
        do_read (BASE, 2048, 3, INCR, OK);
        check_true(rec_n == 8, "2048 beats = 8 bursts of 256");

        $display("--- 3. single beats and byte strobes");
        do_write(BASE + 32'h0040, 1, 3, INCR, 32'h0000_0A01, 8'hFF, OK);
        check_burst(0, BASE + 32'h0040, 1);
        do_read (BASE + 32'h0040, 1, 3, INCR, OK);
        do_write(BASE + 32'h0048, 1, 3, INCR, 32'h0000_0A02, 8'h0F, OK);       // low half
        do_write(BASE + 32'h0048, 1, 3, INCR, 32'h0000_0A03, 8'hA0, OK);       // two bytes of the high half
        do_read (BASE + 32'h0048, 1, 3, INCR, OK);
        do_write(BASE + 32'h0050, 1, 3, INCR, 32'h0000_0A04, 8'h00, OK);       // no strobes: nothing changes
        do_read (BASE + 32'h0050, 1, 3, INCR, OK);

        $display("--- 4. splitting at 256 beats and at 4 KB boundaries");
        do_write(BASE + 32'h0000, 256, 3, INCR, 32'h5B11_0001, '1, OK);        // just fits
        check_true(rec_n == 1, "one burst");
        do_write(BASE + 32'h0000, 257, 3, INCR, 32'h5B11_0002, '1, OK);        // one beat too many
        check_true(rec_n == 2, "two bursts");
        check_burst(0, BASE + 32'h0000, 256);
        check_burst(1, BASE + 32'h0800, 1);
        do_read (BASE + 32'h0000, 257, 3, INCR, OK);
        do_write(BASE + 32'h0FC0, 8, 3, INCR, 32'h5B11_0003, '1, OK);          // ends at 0x0FFF
        check_true(rec_n == 1, "one burst, ends exactly at the boundary");
        do_write(BASE + 32'h0FC0, 9, 3, INCR, 32'h5B11_0004, '1, OK);          // one beat into the next page
        check_true(rec_n == 2, "two bursts");
        check_burst(0, BASE + 32'h0FC0, 8);
        check_burst(1, BASE + 32'h1000, 1);
        do_read (BASE + 32'h0FC0, 9, 3, INCR, OK);
        do_read (BASE + 32'h1F80, 300, 3, INCR, OK);                           // both limits in one command
        check_true(rec_n == 3, "three bursts");
        check_burst(0, BASE + 32'h1F80, 16);                                   // up to the boundary
        check_burst(1, BASE + 32'h2000, 256);                                  // longest burst
        check_burst(2, BASE + 32'h2800, 28);                                   // the rest

        $display("--- 5. narrow and unaligned transfers");
        do_write(BASE + 32'h0400, 8, 0, INCR, 32'h0A00_0001, '1, OK);          // 8 single bytes
        do_read (BASE + 32'h0400, 1, 3, INCR, OK);
        do_write(BASE + 32'h0413, 4, 2, INCR, 32'h0A00_0002, '1, OK);          // words, start 0x..13
        do_read (BASE + 32'h0410, 2, 3, INCR, OK);
        do_read (BASE + 32'h0423, 5, 1, INCR, OK);
        do_write(BASE + 32'h0FF3, 4, 3, INCR, 32'h0A00_0003, '1, OK);          // unaligned AND split
        check_burst(0, BASE + 32'h0FF3, 2);
        check_burst(1, BASE + 32'h1000, 2);                                    // second burst is aligned
        do_read (BASE + 32'h0FF0, 4, 3, INCR, OK);
        do_write(BASE + 32'h1FFA, 8, 1, INCR, 32'h0A00_0004, '1, OK);          // halfwords, split
        check_burst(0, BASE + 32'h1FFA, 3);
        check_burst(1, BASE + 32'h2000, 5);
        do_read (BASE + 32'h1FF8, 4, 3, INCR, OK);
        do_read (BASE + 32'h0EFF, 300, 0, INCR, OK);                           // bytes: 257 left in the page
        check_true(rec_n == 3, "three bursts");
        check_burst(0, BASE + 32'h0EFF, 256);
        check_burst(1, BASE + 32'h0FFF, 1);
        check_burst(2, BASE + 32'h1000, 43);

        $display("--- 6. WRAP and FIXED: always one burst");
        do_write(BASE + 32'h0FF0, 4, 3, WRAP, 32'h3A00_0001, '1, OK);          // 0xFF0 0xFF8 0xFE0 0xFE8
        check_true(rec_n == 1, "WRAP next to a boundary is not split");
        check_burst(0, BASE + 32'h0FF0, 4);
        do_read (BASE + 32'h0FE0, 4, 3, INCR, OK);
        do_write(BASE + 32'h0578, 16, 3, WRAP, 32'h3A00_0002, '1, OK);
        do_read (BASE + 32'h0500, 16, 3, INCR, OK);
        do_read (BASE + 32'h0594, 8, 2, WRAP, OK);                             // narrow WRAP
        do_write(BASE + 32'h0FF8, 16, 3, FIXED, 32'hF1C0_0001, '1, OK);        // last beat wins
        check_true(rec_n == 1, "FIXED next to a boundary is not split");
        check_burst(0, BASE + 32'h0FF8, 16);
        do_read (BASE + 32'h0FF8, 1, 3, INCR, OK);
        do_read (BASE + 32'h0608, 3, 3, FIXED, OK);
        check_memory();

        $display("--- 7. error responses");
        do_write(BASE + 32'h4000, 4, 3, INCR, 32'hBAD0_0001, '1, ERR);         // just above the memory
        do_read (BASE + 32'h4000, 4, 3, INCR, ERR);
        do_read (BASE + 32'h0040, 1, 3, INCR, OK);                             // error flag cleared again
        do_write(BASE + 32'h3FF0, 6, 3, INCR, 32'hBAD0_0002, '1, ERR);         // burst 0 okay, burst 1 fails
        check_true(rec_n == 2, "two bursts");
        do_read (BASE + 32'h3FF0, 6, 3, INCR, ERR);                            // rd_err only on beats 2..5
        do_write(BASE - 32'h0010, 6, 3, INCR, 32'hBAD0_0003, '1, ERR);         // burst 0 fails, burst 1 okay
        check_true(rec_n == 2, "the command continues after an error");
        do_read (BASE - 32'h0010, 6, 3, INCR, ERR);
        check_memory();

        $display("--- 8. slow slave: every channel stalled in turn");
        aw_stall = 5; do_write(BASE + 32'h0FE0, 8, 3, INCR, 32'h5100_0001, '1, OK); knobs_default();
        w_stall  = 2; do_write(BASE + 32'h1FE0, 8, 3, INCR, 32'h5100_0002, '1, OK); knobs_default();
        b_stall  = 5; do_write(BASE + 32'h2FE0, 8, 3, INCR, 32'h5100_0003, '1, OK); knobs_default();
        ar_stall = 5; do_read (BASE + 32'h0FE0, 8, 3, INCR, OK);                    knobs_default();
        r_stall  = 2; do_read (BASE + 32'h1FE0, 8, 3, INCR, OK);                    knobs_default();
                      do_read (BASE + 32'h2FE0, 8, 3, INCR, OK);

        $display("--- 9. slow user logic");
        wr_gap = 3; do_write(BASE + 32'h0FE0, 8, 3, INCR, 32'h5200_0001, '1, OK); knobs_default();
        rd_gap = 3; do_read (BASE + 32'h0FE0, 8, 3, INCR, OK);                    knobs_default();
        wr_gap = 1; w_stall = 1;
                    do_write(BASE + 32'h0700, 8, 3, INCR, 32'h5200_0002, '1, OK); knobs_default();
        rd_gap = 1; r_stall = 2;
                    do_read (BASE + 32'h0700, 8, 3, INCR, OK);                    knobs_default();
        check_memory();

        $display("--- 10. address and write data are independent");
        aw_stall = 12;
        fork
            do_write(BASE + 32'h0740, 4, 3, INCR, 32'h1DE0_0001, '1, OK);
            begin
                repeat (8) @(negedge clk);
                check_true(AWVALID && !AWREADY, "AWVALID still waiting for AWREADY");
                check_true(WVALID, "WVALID high at the same time");
                check_true(!BREADY, "BREADY low until address and data are accepted");
            end
        join
        knobs_default();
        do_read(BASE + 32'h0740, 4, 3, INCR, OK);

        data_first = 1; aw_stall = 12;                                         // slave takes all data first
        fork
            do_write(BASE + 32'h0760, 4, 3, INCR, 32'h1DE0_0002, '1, OK);
            begin
                while (!(WVALID && WREADY && WLAST)) @(negedge clk);
                repeat (2) @(negedge clk);
                check_true(w_cnt == 4 && !WVALID, "all 4 data beats accepted before the address");
                check_true(AWVALID && !AWREADY, "AWVALID still waiting for AWREADY");
                check_true(!BREADY, "BPI does not wait for the response yet");
            end
        join
        do_read (BASE + 32'h0760, 4, 3, INCR, OK);
        do_write(BASE + 32'h2FF0, 6, 3, INCR, 32'h1DE0_0003, '1, OK);          // same for both bursts of a split
        check_true(rec_n == 2, "two bursts");
        do_read (BASE + 32'h2FF0, 6, 3, INCR, OK);
        do_write(BASE + 32'h0748, 1, 3, INCR, 32'h1DE0_0004, '1, OK);          // single beat
        knobs_default();
        do_read (BASE + 32'h0740, 4, 3, INCR, OK);

        $display("--- 11. next command already waiting");
        fork
            do_write(BASE + 32'h0780, 4, 3, INCR, 32'hB2B0_0001, '1, OK);
            begin                                                              // raise it in the middle
                logic early;
                repeat (4) @(negedge clk);
                cmd_valid = 1; cmd_we = 0; cmd_addr = BASE + 32'h0780; cmd_len = 16'd3;
                cmd_size = 3'd3; cmd_burst = INCR;
                early = 0;
                while (!rsp_valid) begin
                    if (cmd_ready) early = 1;
                    @(negedge clk);
                end
                check_true(!early, "cmd_ready low while a command runs");
            end
        join
        do_read(BASE + 32'h0780, 4, 3, INCR, OK);                              // same command, taken now

        $display("--- 12. latency without stalls (command handshake to rsp_valid)");
        check_latency(1);
        check_latency(4);
        check_latency(16);

        $display("--- 13. reset in the middle of a command");
        send_cmd(1'b0, BASE + 32'h0100, 8, 3, INCR);                           // (a) read data waiting
        while (!rd_valid) @(negedge clk);
        pulse_reset("reset during read data");
        do_read(BASE + 32'h0100, 8, 3, INCR, OK);

        aw_stall = 100;                                                        // (b) AW and W waiting
        send_cmd (1'b1, BASE + 32'h4000, 8, 3, INCR);                          // (address outside the memory)
        send_data(BASE + 32'h4000, 8, 3, INCR, 32'h4E50_0001, '1, 1);
        check_true(AWVALID && WVALID, "AWVALID and WVALID waiting");
        pulse_reset("reset during a write request");
        do_write(BASE + 32'h0900, 8, 3, INCR, 32'h4E50_0002, '1, OK);

        b_stall = 100;                                                         // (c) waiting for B
        send_cmd (1'b1, BASE + 32'h0A00, 4, 3, INCR);
        send_data(BASE + 32'h0A00, 4, 3, INCR, 32'h4E50_0003, '1, 4);
        while (!BREADY) @(negedge clk);
        repeat (3) @(negedge clk);
        pulse_reset("reset while waiting for the write response");
        do_read(BASE + 32'h0900, 40, 3, INCR, OK);                             // both writes are in memory
        check_memory();

        repeat (5) @(negedge clk);
        $display("----------------------------------------------");
        if (errors == 0) $display("PASS: all %0d checks passed", checks);
        else             $display("FAIL: %0d errors in %0d checks", errors, checks);
        $finish;
    end

    // stop a hung test instead of simulating forever
    initial begin
        #2_000_000;
        $display("FAIL: timeout (the DUT or a task is stuck)");
        $finish;
    end

endmodule
