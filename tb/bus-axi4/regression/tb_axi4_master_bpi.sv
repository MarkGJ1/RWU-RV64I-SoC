`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axi4_master_bpi.sv : random self-checking testbench for axi4_master_bpi
//
// Files:  axi4_master_bpi.sv  axi4_mem_slave_bpi.sv  generic_bram.sv
//         tb_axi4_master_bpi.sv
// Top:    tb_axi4_master_bpi
// Read tb_axi4_master_bpi_directed.sv first, it is the easy one.
//
//   testbench --cmd/wr/rd/rsp--> axi4_master_bpi (DUT) --AXI4--+--> slave model
//             (user logic)                                     +--> axi4_mem_slave_bpi
//                                                                   + generic_bram
// Phases (each starts by filling the 64 KB memory with one 8192-beat command)
//   1. slave model   random pauses and error responses. The model may take the
//                    write data before the address, or the address first.
//   2. our slave     the real pair. Errors come from addresses outside the memory.
//
// Stimulus: one random command after the other: burst type, length (1 to 2000
// beats), size, start address (also unaligned and close to a 4 KB boundary),
// strobes, speed of the user and of the slave. Some commands are cut by a reset.
// Inputs carry random junk while their VALID is low.
//
// Checking
//   * every AXI burst: address, length, size, type. The expected beat addresses
//     and the split points are worked out here (IHI0022H A3.4.1, 4 KB rule).
//   * every W beat: data, strobes, WLAST
//   * every read item: data against a reference memory, rd_err, rd_last
//   * rsp_valid once, for one cycle, after everything else; rsp_err; beat counts
//   * every cycle: VALID and payload stable until READY, no X on handshakes
//   * coverage counters: a hole is reported as a failure
//
// Options (plusargs):  +SEED=<n>  +NUM=<n> (commands per phase)  +VCD
// The coverage check needs NUM >= 1000 and is skipped below that.
//
// Stimulus is driven after the falling clock edge, the DUT changes on the rising
// edge, so there are no races. Each cycle is drive(), check(), then book().
//
// Run (Verilator 5):
//   $ verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
//       tb_axi4_master_bpi.sv axi4_master_bpi.sv axi4_mem_slave_bpi.sv \
//       generic_bram.sv --top-module tb_axi4_master_bpi
//   $ ./obj_dir/Vtb_axi4_master_bpi +SEED=1 +NUM=3000
// -----------------------------------------------------------------------------
module tb_axi4_master_bpi;

    // ------------------------------------------------------------- config
    localparam int DW         = 64;
    localparam int AW         = 32;
    localparam int IW         = 4;
    localparam int LW         = 16;
    localparam int NB         = DW/8;
    localparam int MEM_ADDR_W = 16;                            // 64 KB at address 0
    localparam int MEM_BYTES  = 2**MEM_ADDR_W;
    localparam int MEM_WORDS  = MEM_BYTES / NB;
    localparam int MAX_BEATS  = MEM_WORDS;                     // the fill command
    localparam int MAX_BURSTS = 64;

    localparam logic [IW-1:0] AXI_ID = 4'h5;
    localparam logic [2:0]    PROT   = 3'b100;
    localparam logic [3:0]    CACHE  = 4'b0010;

    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;

    // ------------------------------------------------------------- clock / DUT
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    always #5 clk = ~clk;

    logic           cmd_valid = 0, cmd_we = 0, wr_valid = 0, rd_ready = 0;
    logic [AW-1:0]  cmd_addr = '0;
    logic [LW-1:0]  cmd_len = '0;
    logic [2:0]     cmd_size = '0;
    logic [1:0]     cmd_burst = '0;
    logic [DW-1:0]  wr_data = '0;
    logic [NB-1:0]  wr_strb = '0;
    logic           cmd_ready, wr_ready, rd_valid, rd_err, rd_last, rsp_valid, rsp_err;
    logic [DW-1:0]  rd_data;

    logic           AWVALID, AWREADY, WVALID, WREADY, WLAST, BVALID, BREADY;
    logic           ARVALID, ARREADY, RVALID, RREADY, RLAST;
    logic [IW-1:0]  AWID, ARID, BID, RID;
    logic [AW-1:0]  AWADDR, ARADDR;
    logic [7:0]     AWLEN, ARLEN;
    logic [2:0]     AWSIZE, ARSIZE, AWPROT, ARPROT;
    logic [1:0]     AWBURST, ARBURST, BRESP, RRESP;
    logic           AWLOCK, ARLOCK;
    logic [3:0]     AWCACHE, ARCACHE, AWQOS, ARQOS, AWREGION, ARREGION;
    logic [DW-1:0]  WDATA, RDATA;
    logic [NB-1:0]  WSTRB;

    axi4_master_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .LEN_W(LW),
        .AXI_ID(AXI_ID), .PROT(PROT), .CACHE(CACHE)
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

    // ------------------------------------------------------------- the two slaves
    logic real_slave = 0;                                      // 1 = axi4_mem_slave_bpi

    // slave model: driven by drive()
    logic           m_awready = 0, m_wready = 0, m_bvalid = 0, m_arready = 0;
    logic           m_rvalid = 0, m_rlast = 0;
    logic [IW-1:0]  m_id = '0;
    logic [1:0]     m_bresp = '0, m_rresp = '0;
    logic [DW-1:0]  m_rdata = '0;

    // our slave
    logic           s_awready, s_wready, s_bvalid, s_arready, s_rvalid, s_rlast;
    logic [IW-1:0]  s_bid, s_rid;
    logic [1:0]     s_bresp, s_rresp;
    logic [DW-1:0]  s_rdata;

    logic                              mem_en, mem_we;
    logic [MEM_ADDR_W-$clog2(NB)-1:0]  mem_addr;
    logic [DW-1:0]                     mem_wdata, mem_rdata;
    logic [NB-1:0]                     mem_wstrb;

    axi4_mem_slave_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .MEM_ADDR_W(MEM_ADDR_W), .BASE_ADDR('0)
    ) u_slave (
        .ACLK(clk), .ARESETn(rstn),
        .AWVALID(AWVALID && real_slave), .AWREADY(s_awready), .AWID, .AWADDR, .AWLEN, .AWSIZE,
        .AWBURST, .AWLOCK, .AWCACHE, .AWPROT, .AWQOS, .AWREGION,
        .WVALID(WVALID && real_slave), .WREADY(s_wready), .WDATA, .WSTRB, .WLAST,
        .BVALID(s_bvalid), .BREADY(BREADY && real_slave), .BID(s_bid), .BRESP(s_bresp),
        .ARVALID(ARVALID && real_slave), .ARREADY(s_arready), .ARID, .ARADDR, .ARLEN, .ARSIZE,
        .ARBURST, .ARLOCK, .ARCACHE, .ARPROT, .ARQOS, .ARREGION,
        .RVALID(s_rvalid), .RREADY(RREADY && real_slave), .RID(s_rid), .RDATA(s_rdata),
        .RRESP(s_rresp), .RLAST(s_rlast),
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    generic_bram #(.DATA_W(DW), .MEM_ADDR_W(MEM_ADDR_W)) u_mem (
        .ACLK(clk),
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    assign AWREADY = real_slave ? s_awready : m_awready;
    assign WREADY  = real_slave ? s_wready  : m_wready;
    assign BVALID  = real_slave ? s_bvalid  : m_bvalid;
    assign BID     = real_slave ? s_bid     : m_id;
    assign BRESP   = real_slave ? s_bresp   : m_bresp;
    assign ARREADY = real_slave ? s_arready : m_arready;
    assign RVALID  = real_slave ? s_rvalid  : m_rvalid;
    assign RID     = real_slave ? s_rid     : m_id;
    assign RDATA   = real_slave ? s_rdata   : m_rdata;
    assign RRESP   = real_slave ? s_rresp   : m_rresp;
    assign RLAST   = real_slave ? s_rlast   : m_rlast;

    initial if ($test$plusargs("VCD")) begin
        $dumpfile("tb.vcd");
        $dumpvars(0, tb_axi4_master_bpi);
    end

    // ------------------------------------------------------------- errors, random numbers
    int errs = 0, cycles = 0, cmd_no = 0;

    task automatic fail(input string msg);
        errs++;
        if (errs <= 20) $display("[%0t] ERROR (command %0d): %s", $time, cmd_no, msg);
        if (errs == 200) finish_test();                        // hopeless, stop here
    endtask

    // xorshift32: repeatable for a given SEED within one simulator
    logic [31:0] rng = 32'h1;
    function automatic logic [31:0] rnd32();
        rng = rng ^ (rng << 13);
        rng = rng ^ (rng >> 17);
        rng = rng ^ (rng << 5);
        return rng;
    endfunction
    function automatic int rnd(input int n);                   // 0 .. n-1
        return int'((rnd32() >> 4) % 32'(n));
    endfunction
    function automatic logic chance(input int percent);
        return rnd(100) < percent;
    endfunction

    // ------------------------------------------------------------- the current command
    logic          we;
    int            len, size;                                  // len = number of beats
    logic [1:0]    burst;
    logic [AW-1:0] addr, offs;                                 // addr = offs + address outside the memory
    logic          outside;

    logic [AW-1:0] beat_a   [0:MAX_BEATS-1];                   // address of each beat
    logic [DW-1:0] beat_d   [0:MAX_BEATS-1];                   // write data
    logic [NB-1:0] beat_s   [0:MAX_BEATS-1];                   // write strobes
    logic          beat_err [0:MAX_BEATS-1];                   // expected rd_err
    int            n_bursts;
    logic [AW-1:0] bst_a    [0:MAX_BURSTS-1];                  // expected AxADDR
    int            bst_end  [0:MAX_BURSTS-1];                  // beats up to and including this burst
    logic          bst_err  [0:MAX_BURSTS-1];                  // expected write error
    logic          any_err;

    int   p_user, p_slave, order, cmd_delay;                   // pace in percent per cycle
    int   reset_at;                                            // reset in this cycle, -1 = never
    logic reset_in_resp;                                       // reset while the response is awaited

    logic [DW-1:0] ref_mem [0:MEM_WORDS-1];

    // progress
    logic cmd_done, aw_done, ar_done, done;
    int   n_wr, n_rd, n_w, n_r, cur;                           // items / beats so far, current burst

    // coverage
    int cov_kind [0:1][0:2][0:3];                              // [write][burst][size]
    int cov_split = 0, cov_len1 = 0, cov_len256 = 0, cov_unal = 0, cov_werr = 0, cov_rerr = 0;
    int cov_wfirst = 0, cov_awfirst = 0, cov_strb0 = 0, cov_b2b = 0;
    int cov_wstall = 0, cov_rstall = 0, cov_ugap = 0;
    int cov_rst_w = 0, cov_rst_b = 0, cov_rst_r = 0;

    function automatic int first_beat(input int b);
        if (b == 0) return 0;
        return bst_end[b-1];
    endfunction

    // choose a random legal command and work out everything the DUT has to do
    task automatic new_command(input logic fill);
        int bytes, lo, k;
        logic [AW-1:0] base, wrap_lo;
        bytes = 0;
        we    = fill || chance(50);
        size  = chance(60) ? 3 : rnd(4);
        k     = rnd(6);
        burst = (k < 4) ? INCR : (k == 4) ? FIXED : WRAP;
        case (burst)
            WRAP:    len = 2 << rnd(4);
            FIXED:   len = 1 + rnd(16);
            default: begin
                k = rnd(40);
                if      (k == 0) len = 1 + rnd(2000);
                else if (k < 4)  len = 1 + rnd(300);
                else if (k < 6)  len = 255 + rnd(3);
                else             len = 1 + rnd(24);
            end
        endcase
        offs = AW'(rnd(MEM_BYTES));
        if (chance(50)) offs = (offs & 32'hF000) + 4096 - 1 - AW'(rnd(200));   // near a page end
        if (fill) begin size = 3; burst = INCR; len = MEM_WORDS; offs = '0; end
        bytes = 1 << size;
        base  = (offs >> size) << size;
        if (burst == WRAP || chance(50)) offs = base;
        if (burst == INCR && int'(base) + len * bytes > MEM_BYTES)
            len = (MEM_BYTES - int'(base)) / bytes;

        outside = !fill && real_slave && chance(8);
        addr    = offs;
        if (outside) addr = offs + (AW'(1 + rnd(65535)) << MEM_ADDR_W);

        // beats (IHI0022H A3.4.1)
        wrap_lo = (offs / AW'(bytes * len)) * AW'(bytes * len);
        for (int i = 0; i < len; i++) begin
            case (burst)
                FIXED:   beat_a[i] = offs;
                WRAP:    beat_a[i] = wrap_lo + ((offs - wrap_lo + AW'(i * bytes)) % AW'(bytes * len));
                default: beat_a[i] = (i == 0) ? offs : base + AW'(i * bytes);
            endcase
            beat_d[i] = {rnd32(), rnd32()};
            lo = int'(beat_a[i][2:0]);
            for (int b = 0; b < NB; b++)
                beat_s[i][b] = (b >= lo) && (b < ((lo >> size) << size) + bytes);
            if (!fill && chance(30)) beat_s[i] = beat_s[i] & NB'(rnd32());
            beat_err[i] = outside || (!fill && !real_slave && chance(2));
        end

        // bursts: a new one after 256 beats and at every 4 KB boundary
        n_bursts = 0;
        for (int i = 0; i < len; i++) begin
            if (i == 0 || (burst == INCR && (i - first_beat(n_bursts-1) == 256
                                             || beat_a[i][AW-1:12] != beat_a[i-1][AW-1:12]))) begin
                bst_a[n_bursts]   = beat_a[i] + (addr - offs);
                bst_err[n_bursts] = outside || (!fill && !real_slave && chance(10));
                n_bursts++;
            end
            bst_end[n_bursts-1] = i + 1;
        end
        any_err = 0;
        if (we) for (int i = 0; i < n_bursts; i++) any_err = any_err || bst_err[i];
        else    for (int i = 0; i < len; i++)      any_err = any_err || beat_err[i];

        p_user    = chance(60) ? 100 : 10 + rnd(90);
        p_slave   = chance(60) ? 100 : 10 + rnd(90);
        order     = rnd(4);                                    // 1: slave takes W first, 2: AW first
        cmd_delay = chance(75) ? 0 : rnd(5);
        reset_at  = (!fill && chance(3)) ? rnd(40 + len) : -1;
        reset_in_resp = !fill && we && chance(2);

        cmd_done = 0; aw_done = 0; ar_done = 0; done = 0;
        n_wr = 0; n_rd = 0; n_w = 0; n_r = 0; cur = 0;

        cov_kind[we][burst][size]++;
        if (n_bursts > 1)       cov_split++;
        if (len == 1)           cov_len1++;
        for (int i = 0; i < n_bursts; i++)
            if (bst_end[i] - first_beat(i) == 256) cov_len256++;
        if (offs != base)       cov_unal++;
        if (any_err &&  we)     cov_werr++;
        if (any_err && !we)     cov_rerr++;
    endtask

    // ------------------------------------------------------------- drive one cycle
    task automatic drive(input int cyc);
        logic all_w;                                           // all W beats of this burst taken

        // user: command
        if (!cmd_done && cyc >= cmd_delay) begin
            cmd_valid = 1; cmd_we = we; cmd_addr = addr; cmd_len = LW'(len - 1);
            cmd_size = 3'(size); cmd_burst = burst;
        end else begin
            cmd_valid = 0; cmd_we = 1'(rnd32()); cmd_addr = rnd32(); cmd_len = LW'(rnd32());
            cmd_size = 3'(rnd32()); cmd_burst = 2'(rnd32());
        end
        // user: write data. Once valid it stays until it is taken.
        if (!wr_valid) begin
            wr_valid = we && n_wr < len && chance(p_user);
            wr_data  = {rnd32(), rnd32()};
            wr_strb  = NB'(rnd32());
            if (wr_valid) begin wr_data = beat_d[n_wr]; wr_strb = beat_s[n_wr]; end
        end
        rd_ready = chance(p_user);

        // slave model
        all_w     = (cur < n_bursts) && (n_w == bst_end[cur]);
        m_awready = we && !aw_done && chance(p_slave) && !(order == 1 && !all_w);
        m_wready  = chance(p_slave) && !(order == 2 && !aw_done);
        m_arready = !we && !ar_done && chance(p_slave);
        m_id      = IW'(rnd32());                              // the DUT ignores BID and RID
        if (!m_bvalid) begin
            m_bvalid = we && aw_done && all_w && chance(p_slave);
            m_bresp  = 2'(rnd32());
            if (m_bvalid) m_bresp = {bst_err[cur], 1'(rnd32()) && bst_err[cur]};
        end
        if (!m_rvalid) begin
            m_rvalid = !we && ar_done && chance(p_slave);
            m_rresp  = 2'(rnd32());
            m_rdata  = {rnd32(), rnd32()};
            m_rlast  = 1'(rnd32());
            if (m_rvalid) begin
                m_rresp = {beat_err[n_r], 1'(rnd32()) && beat_err[n_r]};
                m_rdata = ref_mem[beat_a[n_r][MEM_ADDR_W-1:3]];
                m_rlast = (n_r + 1 == bst_end[cur]);
            end
        end
        #1;
    endtask

    // ------------------------------------------------------------- check one cycle
    localparam int AX_W = AW + 8 + 3 + 2;
    logic hs_cmd = 0, hs_wr = 0, hs_rd = 0, hs_aw = 0, hs_w = 0, hs_b = 0, hs_ar = 0, hs_r = 0;
    logic saw_rsp = 0, saw_err = 0;
    logic aw_held = 0, ar_held = 0, w_held = 0;                // VALID waited for READY
    logic [AX_W-1:0]  aw_old, ar_old;
    logic [DW+NB:0]   w_old;

    task automatic check_burst(input string ch, input logic [AX_W-1:0] got);
        logic [AX_W-1:0] want;
        if (cur >= n_bursts) fail($sformatf("%s: burst too many", ch));
        else begin
            want = {bst_a[cur], 8'(bst_end[cur] - first_beat(cur) - 1), 3'(size), burst};
            if (got !== want)
                fail($sformatf("%s burst %0d: addr/len/size/type %h, expected %h", ch, cur, got, want));
        end
    endtask

    task automatic check();
        logic [AX_W-1:0] aw_now, ar_now;
        logic [12:0]     word;

        aw_now = {AWADDR, AWLEN, AWSIZE, AWBURST};
        ar_now = {ARADDR, ARLEN, ARSIZE, ARBURST};
        hs_cmd = cmd_valid && cmd_ready;  hs_wr = wr_valid && wr_ready;  hs_rd = rd_valid && rd_ready;
        hs_aw  = AWVALID && AWREADY;      hs_w  = WVALID && WREADY;      hs_b  = BVALID && BREADY;
        hs_ar  = ARVALID && ARREADY;      hs_r  = RVALID && RREADY;
        saw_rsp = rsp_valid;              saw_err = rsp_err;

        if (^{cmd_ready, wr_ready, rd_valid, rsp_valid, AWVALID, WVALID, BREADY, ARVALID, RREADY} === 1'bx)
            fail("X on a handshake output");
        if (!rstn) begin                                       // asynchronous: outputs drop at once
            if ({cmd_ready, wr_ready, rd_valid, rsp_valid, AWVALID, WVALID, BREADY, ARVALID, RREADY} !== 9'b0)
                fail("output high in reset");
            aw_held = 0; ar_held = 0; w_held = 0;
        end
        if (aw_held && !(AWVALID && aw_now === aw_old)) fail("AW changed while waiting for AWREADY");
        if (ar_held && !(ARVALID && ar_now === ar_old)) fail("AR changed while waiting for ARREADY");
        if (w_held  && !(WVALID && {WDATA, WSTRB, WLAST} === w_old)) fail("W changed while waiting for WREADY");
        aw_held = AWVALID && !AWREADY;  aw_old = aw_now;
        ar_held = ARVALID && !ARREADY;  ar_old = ar_now;
        w_held  = WVALID && !WREADY;    w_old  = {WDATA, WSTRB, WLAST};

        if (hs_cmd && cmd_done)      fail("command accepted twice");
        if (rsp_valid && !cmd_done)  fail("rsp_valid without a command");

        // ---- address channels
        if (AWVALID) begin
            if (!we || !cmd_done || aw_done) fail("unexpected AWVALID");
            check_burst("AW", aw_now);
            if ({AWID, AWPROT, AWCACHE, AWLOCK, AWQOS, AWREGION} !== {AXI_ID, PROT, CACHE, 9'b0})
                fail("AW: wrong constant signal");
        end
        if (ARVALID) begin
            if (we || !cmd_done || ar_done) fail("unexpected ARVALID");
            check_burst("AR", ar_now);
            if ({ARID, ARPROT, ARCACHE, ARLOCK, ARQOS, ARREGION} !== {AXI_ID, PROT, CACHE, 9'b0})
                fail("AR: wrong constant signal");
        end

        // ---- write data
        if (WVALID) begin
            if (!we || cur >= n_bursts || n_w >= bst_end[cur]) fail("W beat too many");
            else begin
                if (WDATA !== beat_d[n_w] || WSTRB !== beat_s[n_w])
                    fail($sformatf("W beat %0d: %h/%b, expected %h/%b", n_w, WDATA, WSTRB, beat_d[n_w], beat_s[n_w]));
                if (WLAST !== (n_w + 1 == bst_end[cur])) fail($sformatf("WLAST wrong on beat %0d", n_w));
                if (hs_w) begin
                    word = beat_a[n_w][MEM_ADDR_W-1:3];
                    if (!outside)
                        for (int i = 0; i < NB; i++)
                            if (beat_s[n_w][i]) ref_mem[word][8*i +: 8] = beat_d[n_w][8*i +: 8];
                    if (!aw_done && !hs_aw) cov_wfirst++;
                    if (beat_s[n_w] == '0)  cov_strb0++;
                end
            end
        end
        if (hs_aw && n_w == first_beat(cur) && !hs_w) cov_awfirst++;

        // ---- write response
        if (hs_b) begin
            if (!we || cur >= n_bursts || !aw_done || n_w != bst_end[cur]) fail("B taken too early");
            else if (BRESP[1] !== bst_err[cur]) fail("BRESP does not fit the address");
        end

        // ---- read data
        if (hs_r !== hs_rd) fail("R beat lost or invented");
        if (hs_rd) begin
            if (we || n_rd >= len) fail("read item too many");
            else begin
                if (rd_err  !== beat_err[n_rd])    fail($sformatf("rd_err wrong on beat %0d", n_rd));
                if (rd_last !== (n_rd == len - 1)) fail($sformatf("rd_last wrong on beat %0d", n_rd));
                word = beat_a[n_rd][MEM_ADDR_W-1:3];
                if (!outside && rd_data !== ref_mem[word])
                    fail($sformatf("rd_data %h on beat %0d, expected %h", rd_data, n_rd, ref_mem[word]));
            end
        end

        // ---- coverage
        if (WVALID && !WREADY)                          cov_wstall++;
        if (RVALID && !RREADY)                          cov_rstall++;
        if (we && cmd_done && !wr_valid && n_wr < len)  cov_ugap++;
    endtask

    // ------------------------------------------------------------- after the clock edge
    task automatic book();
        if (hs_cmd) cmd_done = 1;
        if (hs_wr)  begin n_wr++; wr_valid = 0; end
        if (hs_rd)  n_rd++;
        if (hs_aw)  aw_done = 1;
        if (hs_ar)  ar_done = 1;
        if (hs_w)   n_w++;
        if (hs_b)   begin m_bvalid = 0; aw_done = 0; cur++; end
        if (hs_r)   begin
            m_rvalid = 0; n_r++;
            if (cur < n_bursts && n_r == bst_end[cur]) begin ar_done = 0; cur++; end
        end
        if (saw_rsp) begin
            done = 1;
            if (cur != n_bursts)     fail("rsp_valid before the last burst was finished");
            if (saw_err !== any_err) fail($sformatf("rsp_err %b, expected %b", saw_err, any_err));
            if (we  && !(n_wr == len && n_w == len)) fail("wrong number of write items");
            if (!we && n_rd != len)                  fail("wrong number of read items");
            if (rsp_valid !== 1'b0)                  fail("rsp_valid longer than one cycle");
        end
    endtask

    // rstn is already low and one rising edge has passed
    task automatic finish_reset();
        cmd_valid = 0; wr_valid = 0; rd_ready = 0;
        m_awready = 0; m_wready = 0; m_bvalid = 0; m_arready = 0; m_rvalid = 0;
        hs_cmd = 0; hs_wr = 0; hs_rd = 0; hs_aw = 0; hs_w = 0; hs_b = 0; hs_ar = 0; hs_r = 0;
        aw_held = 0; ar_held = 0; w_held = 0; saw_rsp = 0;
        for (int i = rnd(3); i >= 0; i--) begin
            #1;
            if ({cmd_ready, wr_ready, rd_valid, rsp_valid, AWVALID, WVALID, BREADY, ARVALID, RREADY} !== 9'b0)
                fail("output high in reset");
            if (i > 0) begin @(negedge clk); cycles++; end
        end
        rstn = 1;
    endtask

    // ------------------------------------------------------------- run
    task automatic run_command(input logic fill);
        int cyc;
        logic aborted, in_resp;
        new_command(fill);
        cmd_no++; cyc = 0; aborted = 0;
        while (!done && !aborted) begin
            in_resp = we && aw_done && cur < n_bursts && n_w == bst_end[cur];
            if (cyc == reset_at || (reset_in_resp && in_resp)) begin
                rstn = 0; aborted = 1;
                if      (in_resp)                              cov_rst_b++;
                else if (we && n_w > 0)                        cov_rst_w++;
                else if (!we && n_r > 0)                       cov_rst_r++;
            end
            drive(cyc);
            check();
            if (cyc == 0 && hs_cmd) cov_b2b++;
            @(negedge clk);
            cycles++; cyc++;
            if (aborted) finish_reset();
            else         book();
            if (cyc > 60 * len + 3000) begin
                fail("command does not finish");
                finish_test();
            end
        end
    endtask

    task automatic phase(input string name, input logic use_real, input int n);
        int c0;
        c0 = cycles;
        rstn = 0;
        repeat (3) @(negedge clk);
        real_slave = use_real;
        finish_reset();
        run_command(1);                                        // fill the memory
        repeat (n) run_command(0);
        $display("  %-28s %0d commands, %0d cycles, errors so far: %0d", name, n, cycles - c0, errs);
    endtask

    int seed_v, num;

    task automatic cov(input string name, input int n);
        if (n == 0) fail({"coverage hole: ", name});
    endtask

    task automatic finish_test();
        if (errs == 0) $display("PASS: %0d commands, %0d cycles, no errors", cmd_no, cycles);
        else           $display("FAIL: %0d errors", errs);
        $finish;
        #1000;                                                 // nothing runs after $finish
    endtask

    initial begin
        for (int w = 0; w < 2; w++) for (int b = 0; b < 3; b++) for (int s = 0; s < 4; s++)
            cov_kind[w][b][s] = 0;
        if (!$value$plusargs("SEED=%d", seed_v)) seed_v = 1;
        if (!$value$plusargs("NUM=%d",  num))    num    = 3000;
        rng = 32'h9E37_79B9 ^ 32'(seed_v);
        if (rng == 0) rng = 32'h1;
        $display("tb_axi4_master_bpi: SEED=%0d NUM=%0d", seed_v, num);

        phase("1. slave model", 0, num);
        phase("2. our slave BPI and BRAM", 1, num);

        $display("  coverage: split %0d, 256-beat bursts %0d, 1 beat %0d, unaligned %0d, errors wr %0d rd %0d",
                 cov_split, cov_len256, cov_len1, cov_unal, cov_werr, cov_rerr);
        $display("            W before AW %0d, AW before W %0d, back to back %0d, resets wr %0d resp %0d rd %0d",
                 cov_wfirst, cov_awfirst, cov_b2b, cov_rst_w, cov_rst_b, cov_rst_r);
        if (num >= 1000) begin
            for (int w = 0; w < 2; w++) for (int b = 0; b < 3; b++) for (int s = 0; s < 4; s++)
                cov($sformatf("write=%0d burst type %0d size %0d", w, b, s), cov_kind[w][b][s]);
            cov("split command", cov_split);          cov("1 beat", cov_len1);
            cov("256-beat burst", cov_len256);        cov("unaligned address", cov_unal);
            cov("write error", cov_werr);             cov("read error", cov_rerr);
            cov("W before AW", cov_wfirst);           cov("AW before W", cov_awfirst);
            cov("empty strobes", cov_strb0);          cov("back-to-back commands", cov_b2b);
            cov("WREADY low", cov_wstall);            cov("rd_ready low", cov_rstall);
            cov("wr_valid gap", cov_ugap);            cov("reset during write data", cov_rst_w);
            cov("reset before the write response", cov_rst_b);
            cov("reset during read data", cov_rst_r);
        end
        finish_test();
    end

endmodule
