`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axi4_mem_slave_bpi.sv : random self-checking testbench for axi4_mem_slave_bpi
//
// Files:  axi4_mem_slave_bpi.sv  generic_bram.sv  tb_axi4_mem_slave_bpi.sv
// Top:    tb_axi4_mem_slave_bpi
// Read tb_axi4_mem_slave_bpi_directed.sv first, it is the easy one.
//
//   testbench (AXI4 master) --full AXI4--> axi4_mem_slave_bpi --mem_*--> generic_bram
//
// Phases
//   1. fill      write the whole memory with 256-beat bursts
//   2. random    independent write and read traffic at the same time, 4 profiles
//                (no stalls, slow master, slow responses, everything random)
//   3. reset     reset at a random moment, many times, traffic in between
//   4. random    again after the resets, then compare the memory with the model
//
// Stimulus: random burst type, length, size, start address (also unaligned, at the
// end of a 4 KB page, outside the memory), ID and strobes. Up to two transactions
// per direction are requested ahead. W data may come before its AW. Payloads carry
// random junk while VALID is low.
//
// Checking
//   * reference memory; beat addresses from the formulas of IHI0022H A3.4.1
//   * every B and R beat: ID, response, data, RLAST, order
//   * every cycle: VALID and payload stable until READY, no response without its
//     request, no X, no combinatorial path from an input to a handshake output
//   * speed: no gap inside a burst, limits on the start and response latency
//   * back-door compare of the memory at the end
//   * coverage counters: a hole is reported as a failure
//
// Options (plusargs):  +SEED=<n>  +NUM=<n> (bursts per direction and profile)  +VCD
//
// Stimulus is driven after the falling clock edge, the DUT changes on the rising
// edge, so there are no races. One process does everything, once per cycle: step().
// -----------------------------------------------------------------------------
module tb_axi4_mem_slave_bpi;

    // ------------------------------------------------------------- config
    localparam int            DW         = 64;
    localparam int            AW         = 32;
    localparam int            IW         = 4;
    localparam int            MEM_ADDR_W = 13;                 // 8 KiB = two 4 KB pages
    localparam logic [AW-1:0] BASE       = 32'h1000_0000;
    localparam int            NB         = DW/8;
    localparam int            MEM_BYTES  = 2**MEM_ADDR_W;
    localparam int            MEM_WORDS  = MEM_BYTES / NB;
    localparam int            Q          = 2;                  // transactions requested ahead
    localparam int            MAX_WAIT   = 2;                  // cycles, see the speed checks

    localparam logic [1:0] OKAY = 2'b00, SLVERR = 2'b10;
    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;

    // ------------------------------------------------------------- clock / DUT
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    always #5 clk = ~clk;

    logic            AWVALID = 0, WVALID = 0, WLAST = 0, BREADY = 0, ARVALID = 0, RREADY = 0;
    logic [IW-1:0]   AWID = '0, ARID = '0;
    logic [AW-1:0]   AWADDR = '0, ARADDR = '0;
    logic [7:0]      AWLEN = '0, ARLEN = '0;
    logic [2:0]      AWSIZE = '0, ARSIZE = '0;
    logic [1:0]      AWBURST = '0, ARBURST = '0;
    logic [DW-1:0]   WDATA = '0;
    logic [NB-1:0]   WSTRB = '0;
    logic [15:0]     aw_misc = '0, ar_misc = '0;               // LOCK, CACHE, PROT, QOS, REGION
    logic            AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST;
    logic [IW-1:0]   BID, RID;
    logic [1:0]      BRESP, RRESP;
    logic [DW-1:0]   RDATA;

    logic                              mem_en, mem_we;
    logic [MEM_ADDR_W-$clog2(NB)-1:0]  mem_addr;
    logic [DW-1:0]                     mem_wdata, mem_rdata;
    logic [NB-1:0]                     mem_wstrb;

    axi4_mem_slave_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .MEM_ADDR_W(MEM_ADDR_W), .BASE_ADDR(BASE)
    ) dut (
        .ACLK(clk), .ARESETn(rstn),
        .AWVALID, .AWREADY, .AWID, .AWADDR, .AWLEN, .AWSIZE, .AWBURST,
        .AWLOCK(aw_misc[0]), .AWCACHE(aw_misc[4:1]), .AWPROT(aw_misc[7:5]),
        .AWQOS(aw_misc[11:8]), .AWREGION(aw_misc[15:12]),
        .WVALID, .WREADY, .WDATA, .WSTRB, .WLAST,
        .BVALID, .BREADY, .BID, .BRESP,
        .ARVALID, .ARREADY, .ARID, .ARADDR, .ARLEN, .ARSIZE, .ARBURST,
        .ARLOCK(ar_misc[0]), .ARCACHE(ar_misc[4:1]), .ARPROT(ar_misc[7:5]),
        .ARQOS(ar_misc[11:8]), .ARREGION(ar_misc[15:12]),
        .RVALID, .RREADY, .RID, .RDATA, .RRESP, .RLAST,
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    generic_bram #(.DATA_W(DW), .MEM_ADDR_W(MEM_ADDR_W)) u_mem (
        .ACLK(clk),
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    initial if ($test$plusargs("VCD")) begin
        $dumpfile("tb.vcd");
        $dumpvars(0, tb_axi4_mem_slave_bpi);
    end

    // ------------------------------------------------------------- errors, random numbers
    int errs = 0;

    task automatic fail(input string msg);
        errs++;
        if (errs <= 20) $display("[%0t] ERROR: %s", $time, msg);
        if (errs == 200) finish_test();                       // hopeless, stop here
    endtask

    // xorshift32: repeatable for a given SEED within one simulator
    logic [31:0] rng = 32'h1;
    function automatic logic [31:0] rnd32();
        rng = rng ^ (rng << 13);
        rng = rng ^ (rng >> 17);
        rng = rng ^ (rng << 5);
        return rng;
    endfunction
    function automatic int rnd(input int n);                  // 0 .. n-1
        return int'((rnd32() >> 4) % 32'(n));
    endfunction
    function automatic logic chance(input int percent);
        return rnd(100) < percent;
    endfunction

    // ------------------------------------------------------------- reference model
    logic [DW-1:0] ref_mem [0:MEM_WORDS-1];

    function automatic logic in_range(input logic [AW-1:0] a);
        return a >= BASE && a < BASE + AW'(MEM_BYTES);
    endfunction

    // address of beat n of a burst (IHI0022H A3.4.1)
    function automatic logic [AW-1:0] beat_addr(input logic [AW-1:0] start, input int len,
                                                input int size, input logic [1:0] burst, input int n);
        logic [AW-1:0] nbytes, total, lower, a;
        nbytes = AW'(1) << size;
        if (burst == FIXED || n == 0) return start;
        a = (start / nbytes) * nbytes + AW'(n) * nbytes;
        if (burst == WRAP) begin
            total = nbytes * AW'(len + 1);
            lower = (start / total) * total;
            if (a >= lower + total) a = a - total;
        end
        return a;
    endfunction

    // byte lanes of a beat at address a
    function automatic logic [NB-1:0] beat_lanes(input logic [AW-1:0] a, input int size);
        logic [NB-1:0] s;
        int lo, hi;
        lo = int'(a % NB);
        hi = ((lo >> size) << size) + (1 << size) - 1;
        for (int i = 0; i < NB; i++) s[i] = (i >= lo && i <= hi);
        return s;
    endfunction

    // ------------------------------------------------------------- transactions
    // Two small ring buffers. Counters only grow; entry = counter % Q.
    //   w_gen: created   aw_n: AW accepted   w_n: all W beats accepted   b_n: B taken
    //   r_gen: created   ar_n: AR accepted                               r_n: last R taken
    logic [AW-1:0] w_addr [0:Q-1], r_addr [0:Q-1];
    int            w_len  [0:Q-1], r_len  [0:Q-1];
    int            w_size [0:Q-1], r_size [0:Q-1];
    logic [1:0]    w_bst  [0:Q-1], r_bst  [0:Q-1];
    logic [IW-1:0] w_id   [0:Q-1], r_id   [0:Q-1];
    int w_gen = 0, aw_n = 0, w_n = 0, b_n = 0, w_beat = 0;
    int r_gen = 0, ar_n = 0, r_n = 0, r_beat = 0;

    int w_todo = 0, r_todo = 0;                               // still to create in this phase
    int p_req = 100, p_w = 100, p_b = 100, p_r = 100;         // chance per cycle, in percent
    logic fill = 0;

    // coverage
    int cov_w [0:2][0:3], cov_r [0:2][0:3];                   // [burst][size]
    int cov_werr = 0, cov_rerr = 0, cov_unal = 0, cov_len1 = 0, cov_len256 = 0, cov_pgend = 0;
    int cov_strb0 = 0, cov_bstall = 0, cov_rstall = 0, cov_wgap = 0, cov_both = 0;
    int cov_arwait = 0, cov_awwait = 0, cov_wearly = 0;
    int cov_rst_w = 0, cov_rst_b = 0, cov_rst_r = 0;

    // a random legal burst
    task automatic random_burst(output logic [AW-1:0] addr, output int len, output int size,
                                output logic [1:0] burst);
        int off, total;
        size  = chance(50) ? 3 : rnd(4);
        burst = 2'(rnd(3));
        case (burst)
            FIXED:   len = rnd(16);
            WRAP:    len = (2 << rnd(4)) - 1;
            default: if      (chance(4))  len = 255;
                     else if (chance(20)) len = 0;
                     else                 len = rnd(32);
        endcase
        total = (len + 1) << size;
        off   = chance(40) ? rnd(256) : rnd(MEM_BYTES);       // small range: reads meet writes
        if (burst == WRAP) off = (off >> size) << size;
        if (burst == INCR && (chance(10) || (off % 4096) + total > 4096)) begin
            off = (off / 4096) * 4096 + 4096 - total;         // ends exactly at the 4 KB boundary
            cov_pgend++;
        end
        if (burst != FIXED && (off % (1 << size)) != 0) cov_unal++;
        if (len == 0)   cov_len1++;
        if (len == 255) cov_len256++;
        addr = BASE + AW'(off);
        if (chance(8))
            case (rnd(3))                                     // outside the memory
                0:       addr = addr + AW'(MEM_BYTES);
                1:       addr = addr - AW'(MEM_BYTES);
                default: addr = addr ^ (AW'(1) << (MEM_ADDR_W + rnd(AW - MEM_ADDR_W)));
            endcase
    endtask

    task automatic new_write();
        int k, len, size;
        logic [AW-1:0] addr;
        logic [1:0]    burst;
        k = w_gen % Q;
        random_burst(addr, len, size, burst);
        if (fill) begin
            addr = BASE + AW'((w_gen % 4) * 2048); len = 255; size = 3; burst = INCR;
        end
        w_addr[k] = addr; w_len[k] = len; w_size[k] = size; w_bst[k] = burst;
        w_id[k] = IW'(rnd32());
        cov_w[w_bst[k]][w_size[k]]++;
        if (!in_range(w_addr[k])) cov_werr++;
        w_gen++; w_todo--;
    endtask

    task automatic new_read();
        int k, len, size;
        logic [AW-1:0] addr;
        logic [1:0]    burst;
        k = r_gen % Q;
        random_burst(addr, len, size, burst);
        r_addr[k] = addr; r_len[k] = len; r_size[k] = size; r_bst[k] = burst;
        r_id[k] = IW'(rnd32());
        cov_r[r_bst[k]][r_size[k]]++;
        if (!in_range(r_addr[k])) cov_rerr++;
        r_gen++; r_todo--;
    endtask

    // ------------------------------------------------------------- one clock cycle
    logic hs_aw = 0, hs_w = 0, hs_b = 0, hs_ar = 0, hs_r = 0; // handshakes of the last cycle
    logic hs_wlast = 0, hs_rlast = 0;
    logic b_held = 0, r_held = 0;                             // VALID waited for READY
    logic [IW+1:0]    b_old;
    logic [IW+DW+2:0] r_old;
    int   wait_start = 0, wait_b = 0, wait_r = 0;
    int   cycles = 0, idle = 0;

    task automatic step();
        int k;
        logic [AW-1:0] a;
        logic [NB-1:0] lanes;
        logic [5:0]    outs;
        logic          in_burst_w;

        @(negedge clk);
        cycles++;
        outs = {AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST};

        // ---- finish the handshakes of the last rising edge
        if (hs_aw) begin AWVALID = 0; aw_n++; end
        if (hs_ar) begin ARVALID = 0; ar_n++; end
        if (hs_w)  begin
            WVALID = 0; w_beat++;
            if (hs_wlast) begin w_beat = 0; w_n++; end
        end
        if (hs_b) b_n++;
        if (hs_r) begin
            r_beat++;
            if (hs_rlast) begin r_beat = 0; r_n++; end
        end

        // ---- drive the next cycle
        if (w_todo > 0 && w_gen - b_n < Q) new_write();
        if (r_todo > 0 && r_gen - r_n < Q) new_read();

        if (!AWVALID) begin
            k = aw_n % Q;
            AWVALID = (aw_n < w_gen) && chance(p_req);
            aw_misc = 16'(rnd32());
            if (AWVALID) begin
                AWID = w_id[k]; AWADDR = w_addr[k]; AWLEN = 8'(w_len[k]);
                AWSIZE = 3'(w_size[k]); AWBURST = w_bst[k];
            end else begin
                AWID = IW'(rnd32()); AWADDR = rnd32(); AWLEN = 8'(rnd32());
                AWSIZE = 3'(rnd32()); AWBURST = 2'(rnd32());
            end
        end
        if (!ARVALID) begin
            k = ar_n % Q;
            ARVALID = (ar_n < r_gen) && chance(p_req);
            ar_misc = 16'(rnd32());
            if (ARVALID) begin
                ARID = r_id[k]; ARADDR = r_addr[k]; ARLEN = 8'(r_len[k]);
                ARSIZE = 3'(r_size[k]); ARBURST = r_bst[k];
            end else begin
                ARID = IW'(rnd32()); ARADDR = rnd32(); ARLEN = 8'(rnd32());
                ARSIZE = 3'(rnd32()); ARBURST = 2'(rnd32());
            end
        end
        if (!WVALID) begin
            k = w_n % Q;
            WVALID = (w_n < w_gen) && chance(p_w);
            WDATA  = {rnd32(), rnd32()};
            WSTRB  = NB'(rnd32());
            WLAST  = rnd32() >> 31;
            if (WVALID) begin
                lanes = beat_lanes(beat_addr(w_addr[k], w_len[k], w_size[k], w_bst[k], w_beat), w_size[k]);
                if (fill || chance(60)) WSTRB = lanes;
                else if (chance(10))    WSTRB = '0;
                else                    WSTRB = WSTRB & lanes;
                WLAST = (w_beat == w_len[k]);
            end
        end
        BREADY = chance(p_b);
        RREADY = chance(p_r);
        #1;

        // ---- every cycle
        if (outs !== {AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST})
            fail("a handshake output follows an input in the same cycle");
        if (^{AWREADY, WREADY, BVALID, ARREADY, RVALID} === 1'bx)
            fail("X on a handshake output");
        if (b_held && !(BVALID && {BID, BRESP} === b_old))
            fail("B changed while BVALID waited for BREADY");
        if (r_held && !(RVALID && {RID, RRESP, RLAST, RDATA} === r_old))
            fail("R changed while RVALID waited for RREADY");
        b_held = BVALID && !BREADY;  b_old = {BID, BRESP};
        r_held = RVALID && !RREADY;  r_old = {RID, RRESP, RLAST, RDATA};

        hs_aw = AWVALID && AWREADY;  hs_w = WVALID && WREADY;  hs_b = BVALID && BREADY;
        hs_ar = ARVALID && ARREADY;  hs_r = RVALID && RREADY;
        hs_wlast = WLAST;            hs_rlast = RLAST;

        // ---- write data: update the model
        if (hs_w) begin
            k = w_n % Q;
            a = beat_addr(w_addr[k], w_len[k], w_size[k], w_bst[k], w_beat);
            if (in_range(w_addr[k]))
                for (int i = 0; i < NB; i++)
                    if (WSTRB[i]) ref_mem[(a - BASE) / NB][8*i +: 8] = WDATA[8*i +: 8];
            if (WSTRB == '0) cov_strb0++;
            if (w_n > aw_n || (w_n == aw_n && !hs_aw)) fail("W beat accepted before its AW");
        end

        // ---- write response
        if (BVALID) begin
            k = b_n % Q;
            if (!(aw_n > b_n && w_n > b_n)) fail("BVALID before AW and the last W beat");
            else begin
                if (BID !== w_id[k]) fail($sformatf("BID %0h, expected %0h", BID, w_id[k]));
                if (BRESP !== (in_range(w_addr[k]) ? OKAY : SLVERR))
                    fail($sformatf("BRESP %b for address %h", BRESP, w_addr[k]));
            end
        end

        // ---- read data
        if (RVALID) begin
            k = r_n % Q;
            if (ar_n <= r_n) fail("RVALID before AR");
            else begin
                a = beat_addr(r_addr[k], r_len[k], r_size[k], r_bst[k], r_beat);
                if (RID !== r_id[k]) fail($sformatf("RID %0h, expected %0h", RID, r_id[k]));
                if (RLAST !== (r_beat == r_len[k]))
                    fail($sformatf("RLAST %b on beat %0d of %0d", RLAST, r_beat + 1, r_len[k] + 1));
                if (!in_range(r_addr[k])) begin
                    if (RRESP !== SLVERR) fail($sformatf("RRESP %b for address %h", RRESP, r_addr[k]));
                end else begin
                    if (RRESP !== OKAY) fail($sformatf("RRESP %b for address %h", RRESP, r_addr[k]));
                    if (RDATA !== ref_mem[(a - BASE) / NB])
                        fail($sformatf("RDATA %h at %h, expected %h (burst %b size %0d beat %0d)",
                                       RDATA, a, ref_mem[(a - BASE) / NB], r_bst[k], r_size[k], r_beat));
                end
            end
        end

        // ---- speed (documented behaviour of this DUT, not an AXI rule)
        in_burst_w = (aw_n > w_n);                            // AW accepted, W beats missing
        if (in_burst_w && !WREADY)          fail("WREADY gap inside a write burst");
        if (ar_n > r_n && r_beat > 0 && !RVALID) fail("RVALID gap inside a read burst");
        wait_b     = (w_n > b_n && aw_n > b_n && !BVALID) ? wait_b + 1 : 0;
        wait_r     = (ar_n > r_n && !RVALID)              ? wait_r + 1 : 0;
        wait_start = ((AWVALID || ARVALID) && !hs_aw && !hs_ar && aw_n == b_n && ar_n == r_n)
                     ? wait_start + 1 : 0;
        if (wait_b     > MAX_WAIT) fail("B response too late");
        if (wait_r     > MAX_WAIT) fail("first R beat too late");
        if (wait_start > MAX_WAIT) fail("idle DUT does not accept a request");

        // ---- coverage
        if (AWVALID && ARVALID && aw_n == b_n && ar_n == r_n) cov_both++;
        if (BVALID && !BREADY)            cov_bstall++;
        if (RVALID && !RREADY)            cov_rstall++;
        if (in_burst_w && !WVALID)        cov_wgap++;
        if (ARVALID && aw_n > b_n)        cov_arwait++;
        if (AWVALID && ar_n > r_n)        cov_awwait++;
        if (WVALID && w_n == aw_n && !AWVALID) cov_wearly++;

        // ---- stuck?
        idle = (hs_aw || hs_w || hs_b || hs_ar || hs_r) ? 0 : idle + 1;
        if (idle > 2000 && (w_gen > b_n || r_gen > r_n)) begin
            fail("no handshake for 2000 cycles");
            finish_test();
        end
    endtask

    // ------------------------------------------------------------- phases
    task automatic traffic(input string name, input int nw, input int nr,
                           input int req, input int w, input int b, input int r);
        int c0;
        c0 = cycles; idle = 0;
        w_todo = nw; r_todo = nr; p_req = req; p_w = w; p_b = b; p_r = r;
        while (w_todo > 0 || r_todo > 0 || w_gen > b_n + int'(hs_b) || r_gen > r_n + int'(hs_r && hs_rlast)) step();
        step();                                               // book the last handshake
        $display("  %-28s %0d writes, %0d reads, %0d cycles, errors so far: %0d",
                 name, nw, nr, cycles - c0, errs);
    endtask

    task automatic do_reset();
        // what is being interrupted?
        @(negedge clk);
        if (hs_w)  begin hs_w  = 0; w_beat++; end
        if (BVALID)                              cov_rst_b++;
        else if (RVALID)                         cov_rst_r++;
        else if (WREADY && w_beat > 0)           cov_rst_w++;
        rstn = 0;
        AWVALID = 0; WVALID = 0; ARVALID = 0; BREADY = 0; RREADY = 0;
        repeat (1 + rnd(3)) begin
            @(negedge clk);
            if ({AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST} !== 6'b0) fail("output high in reset");
        end
        // the master forgets everything; the memory keeps the beats already written
        w_gen = 0; aw_n = 0; w_n = 0; b_n = 0; w_beat = 0; r_gen = 0; ar_n = 0; r_n = 0; r_beat = 0;
        hs_aw = 0; hs_w = 0; hs_b = 0; hs_ar = 0; hs_r = 0; b_held = 0; r_held = 0;
        wait_b = 0; wait_r = 0; wait_start = 0; w_todo = 0; r_todo = 0;
        rstn = 1;
    endtask

    int seed_v, num;

    initial begin
        for (int b = 0; b < 3; b++) for (int s = 0; s < 4; s++) begin cov_w[b][s] = 0; cov_r[b][s] = 0; end
        if (!$value$plusargs("SEED=%d", seed_v)) seed_v = 1;
        if (!$value$plusargs("NUM=%d",  num))    num    = 1500;
        rng = 32'h9E37_79B9 ^ 32'(seed_v);
        if (rng == 0) rng = 32'h1;
        $display("tb_axi4_mem_slave_bpi: SEED=%0d NUM=%0d", seed_v, num);

        repeat (3) @(negedge clk);
        do_reset();

        $display("--- 1. fill the memory");
        fill = 1; traffic("256-beat bursts", 4, 0, 100, 100, 100, 100); fill = 0;

        $display("--- 2. random traffic");           //  request   W    B    R  (percent per cycle)
        traffic("no stalls",       num, num, 100, 100, 100, 100);
        traffic("slow master",     num, num,  15,  40, 100, 100);
        traffic("slow responses",  num, num,  60, 100,  25,  35);
        traffic("everything random", num, num, 40,  60,  50,  60);

        $display("--- 3. reset at random moments");
        for (int i = 0; i < 300; i++) begin
            w_todo = 1000; r_todo = 1000; p_req = 30; p_w = 60; p_b = 40; p_r = 50;
            repeat (1 + rnd(60)) step();
            do_reset();
        end
        $display("  300 resets, errors so far: %0d", errs);

        $display("--- 4. random traffic after the resets");
        traffic("everything random", num / 2, num / 2, 40, 60, 50, 60);

        for (int i = 0; i < MEM_WORDS; i++)
            if (u_mem.ram[i] !== ref_mem[i])
                fail($sformatf("memory word %0d is %h, expected %h", i, u_mem.ram[i], ref_mem[i]));

        report_coverage();
        finish_test();
    end

    // ------------------------------------------------------------- end of test
    task automatic cov(input string name, input int v);
        $display("    coverage %-34s %0d", name, v);
        if (v == 0) fail({"coverage hole: ", name});
    endtask

    task automatic report_coverage();
        for (int s = 0; s < 4; s++) begin
            cov($sformatf("write FIXED, %0d-byte beats", 1 << s), cov_w[FIXED][s]);
            cov($sformatf("write INCR,  %0d-byte beats", 1 << s), cov_w[INCR][s]);
            cov($sformatf("write WRAP,  %0d-byte beats", 1 << s), cov_w[WRAP][s]);
            cov($sformatf("read  FIXED, %0d-byte beats", 1 << s), cov_r[FIXED][s]);
            cov($sformatf("read  INCR,  %0d-byte beats", 1 << s), cov_r[INCR][s]);
            cov($sformatf("read  WRAP,  %0d-byte beats", 1 << s), cov_r[WRAP][s]);
        end
        cov("write outside the memory",          cov_werr);
        cov("read outside the memory",           cov_rerr);
        cov("1-beat burst",                      cov_len1);
        cov("256-beat burst",                    cov_len256);
        cov("unaligned INCR start",              cov_unal);
        cov("burst ends at a 4 KB boundary",     cov_pgend);
        cov("write beat without strobes",        cov_strb0);
        cov("W data before its AW",              cov_wearly);
        cov("pause between W beats",             cov_wgap);
        cov("B waits for BREADY",                cov_bstall);
        cov("R waits for RREADY",                cov_rstall);
        cov("AW and AR together at an idle DUT", cov_both);
        cov("AR waits for a write",              cov_arwait);
        cov("AW waits for a read",               cov_awwait);
        cov("reset during a write burst",        cov_rst_w);
        cov("reset while BVALID is high",        cov_rst_b);
        cov("reset while RVALID is high",        cov_rst_r);
    endtask

    task automatic finish_test();
        $display("----------------------------------------------");
        if (errs == 0) $display("PASS: %0d cycles, no errors", cycles);
        else           $display("FAIL: %0d errors in %0d cycles", errs, cycles);
        $finish;
    endtask

    initial begin                                             // global watchdog
        #500_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule
