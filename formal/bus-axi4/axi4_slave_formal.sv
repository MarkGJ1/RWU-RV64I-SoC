// -----------------------------------------------------------------------------
// axi4_slave_formal.sv : formal checker for axi4_mem_slave_bpi, bound into it
//
// Three groups of rules:
//   ap_* / cp_*  Rules of the YosysHQ AXI4 property set for a slave
//                (VERIFY_AGENT_TYPE = DESTINATION), rewritten from SVA property
//                blocks to plain clocked assertions, because the free Yosys
//                cannot read the original. Names are those of the original:
//                ap_ = the slave must do this, cp_ = we assume the master does.
//                https://github.com/YosysHQ-GmbH/SVA-AXI4-FVIP, commit 250f1ff
//                Copyright (C) 2021 Diego Hernandez, Sandia Corporation (ISC)
//   my_*         Our own rules. The set does not check burst length, RLAST
//                position, response codes, addresses or data.
//   inv_*        Relations between the RTL's registers and this checker. They
//                are proven as well; induction needs them.
//
// Assumptions on AxCACHE, AxPROT, AxQOS, AxREGION, AxLOCK, WSTRB and WLAST are
// left out: the slave has to work whatever they are.
//
// f_word is an arbitrary but fixed memory word, so a proof for it holds for all.
// -----------------------------------------------------------------------------
module axi4_slave_formal #(
    parameter int                DATA_W     = 64,
    parameter int                ADDR_W     = 32,
    parameter int                ID_W       = 4,
    parameter int                MEM_ADDR_W = 16,
    parameter logic [ADDR_W-1:0] BASE_ADDR  = '0,
    parameter int                MAXWAIT    = 16
) (
    input logic ACLK, ARESETn,
    input logic AWVALID, AWREADY, WVALID, WREADY, BVALID, BREADY,
    input logic ARVALID, ARREADY, RVALID, RREADY, RLAST,
    input logic [ID_W-1:0]     AWID, BID, ARID, RID,
    input logic [ADDR_W-1:0]   AWADDR, ARADDR,
    input logic [7:0]          AWLEN, ARLEN,
    input logic [2:0]          AWSIZE, ARSIZE,
    input logic [1:0]          AWBURST, ARBURST, BRESP, RRESP,
    input logic [DATA_W-1:0]   WDATA, RDATA,
    input logic [DATA_W/8-1:0] WSTRB,
    // memory side
    input logic                                   mem_en, mem_we,
    input logic [MEM_ADDR_W-$clog2(DATA_W/8)-1:0] mem_addr,
    input logic [DATA_W-1:0]                      mem_wdata,
    input logic [DATA_W/8-1:0]                    mem_wstrb,
    // registers inside the BPI
    input logic [1:0]            state,
    input logic [MEM_ADDR_W-1:0] addr,
    input logic [11:0]           mask,
    input logic [2:0]            size,
    input logic [7:0]            beats,
    input logic [ID_W-1:0]       id,
    input logic                  err
);
    localparam int LANE_W = $clog2(DATA_W/8);
    localparam int WORD_W = MEM_ADDR_W - LANE_W;
    localparam logic [1:0] IDLE = 2'b00, WRITE = 2'b01, BRSP = 2'b11, READ = 2'b10;
    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;

    // ---- burst rules, straight from IHI0022H A3.4.1 ---------------------------
    function automatic logic legal(input logic [ADDR_W-1:0] a, input logic [7:0] len,
                                   input logic [2:0] sz, input logic [1:0] b);
        logic [ADDR_W-1:0] last_a;
        last_a = a + (ADDR_W'(len) << sz);
        legal = (b != 2'b11) && (sz <= 3'(LANE_W))
             && (b != FIXED || len[7:4] == 4'h0)
             && (b != WRAP  || ((len == 8'd1 || len == 8'd3 || len == 8'd7 || len == 8'd15)
                                && (a[6:0] & ~(7'h7f << sz)) == 7'h0))
             && (b != INCR  || last_a[ADDR_W-1:12] == a[ADDR_W-1:12]);
    endfunction

    // address of beat n (0 = first)
    function automatic logic [ADDR_W-1:0] beat_addr(
            input logic [ADDR_W-1:0] a, input logic [7:0] len,
            input logic [2:0] sz, input logic [1:0] b, input logic [8:0] n);
        logic [ADDR_W-1:0] aligned, step, total, lower;
        aligned = (a >> sz) << sz;
        step    = aligned + (ADDR_W'(n) << sz);
        total   = (ADDR_W'(len) + 1) << sz;
        lower   = a & ~(total - 1);
        if (b == FIXED || n == 0)                        beat_addr = a;
        else if (b == WRAP && step >= lower + total)     beat_addr = step - total;
        else                                             beat_addr = step;
    endfunction

    function automatic logic outside(input logic [ADDR_W-1:0] a);
        outside = (a < BASE_ADDR)
               || ({1'b0, a} >= {1'b0, BASE_ADDR} + ((ADDR_W+1)'(1) << MEM_ADDR_W));
    endfunction

    // address bits the RTL may change during the burst, and its address register
    function automatic logic [11:0] ref_mask(input logic [7:0] len, input logic [2:0] sz,
                                             input logic [1:0] b);
        ref_mask = (b == FIXED) ? 12'h0 : (b == WRAP) ? ((12'(len) + 12'd1) << sz) - 12'd1
                                                      : 12'hfff;
    endfunction
    function automatic logic [MEM_ADDR_W-1:0] ref_addr(input logic [ADDR_W-1:0] a,
            input logic [7:0] len, input logic [2:0] sz, input logic [1:0] b,
            input logic [8:0] n);
        logic [11:0] m, s;
        m = ref_mask(len, sz, b);
        s = a[11:0] + (12'(n) << sz);
        ref_addr = a[MEM_ADDR_W-1:0];
        ref_addr[11:0] = (a[11:0] & ~m) | (s & m);
    endfunction

    // ---- what happened in the previous cycle ----------------------------------
    logic past = 1'b0;
    logic q_rst, q_awv, q_awr, q_wv, q_wr, q_bv, q_br, q_arv, q_arr, q_rv, q_rr, q_rlast;
    logic [ID_W-1:0] q_awid, q_arid, q_bid, q_rid;
    logic [ADDR_W-1:0] q_awaddr, q_araddr;
    logic [7:0] q_awlen, q_arlen;
    logic [2:0] q_awsize, q_arsize;
    logic [1:0] q_awburst, q_arburst, q_bresp, q_rresp;
    logic [DATA_W-1:0] q_wdata, q_rdata;
    logic [DATA_W/8-1:0] q_wstrb;
    always_ff @(posedge ACLK) begin
        past <= 1'b1;  q_rst <= ARESETn;
        q_awv <= AWVALID; q_awr <= AWREADY; q_wv <= WVALID; q_wr <= WREADY;
        q_bv <= BVALID; q_br <= BREADY; q_arv <= ARVALID; q_arr <= ARREADY;
        q_rv <= RVALID; q_rr <= RREADY; q_rlast <= RLAST;
        q_awid <= AWID; q_arid <= ARID; q_bid <= BID; q_rid <= RID;
        q_awaddr <= AWADDR; q_araddr <= ARADDR; q_awlen <= AWLEN; q_arlen <= ARLEN;
        q_awsize <= AWSIZE; q_arsize <= ARSIZE; q_awburst <= AWBURST; q_arburst <= ARBURST;
        q_bresp <= BRESP; q_rresp <= RRESP; q_wdata <= WDATA; q_rdata <= RDATA;
        q_wstrb <= WSTRB;
    end
    wire run = past && q_rst && ARESETn;     // this cycle and the last one out of reset

    // ---- reference model: at most one open write and one open read --------------
    wire aw_hs = AWVALID && AWREADY, w_hs = WVALID && WREADY, b_hs = BVALID && BREADY;
    wire ar_hs = ARVALID && ARREADY, r_hs = RVALID && RREADY;

    logic w_open, r_open;                    // address accepted, not finished
    logic [8:0] w_cnt, r_cnt;                // data beats done
    logic [ADDR_W-1:0] w_a, r_a;  logic [7:0] w_l, r_l;  logic [2:0] w_s, r_s;
    logic [1:0] w_b, r_b;         logic [ID_W-1:0] w_i, r_i;

    // the first W beat may come together with AW
    wire [ADDR_W-1:0] cw_a = w_open ? w_a : AWADDR;
    wire [7:0]        cw_l = w_open ? w_l : AWLEN;
    wire [2:0]        cw_s = w_open ? w_s : AWSIZE;
    wire [1:0]        cw_b = w_open ? w_b : AWBURST;
    wire [8:0]        cw_n = w_open ? w_cnt : 9'd0;
    wire [ADDR_W-1:0] w_beat_a = beat_addr(cw_a, cw_l, cw_s, cw_b, cw_n);
    wire [ADDR_W-1:0] r_beat_a = beat_addr(r_a, r_l, r_s, r_b, r_cnt);

    always_ff @(posedge ACLK)
        if (!ARESETn) begin
            w_open <= 1'b0; r_open <= 1'b0; w_cnt <= '0; r_cnt <= '0;
        end else begin
            if (aw_hs) begin
                w_open <= 1'b1;
                w_a <= AWADDR; w_l <= AWLEN; w_s <= AWSIZE; w_b <= AWBURST; w_i <= AWID;
            end else if (b_hs) w_open <= 1'b0;
            if (b_hs)      w_cnt <= '0;
            else if (w_hs) w_cnt <= cw_n + 9'd1;
            if (ar_hs) begin
                r_open <= 1'b1; r_cnt <= '0;
                r_a <= ARADDR; r_l <= ARLEN; r_s <= ARSIZE; r_b <= ARBURST; r_i <= ARID;
            end else if (r_hs) begin
                r_cnt <= r_cnt + 9'd1;
                if (RLAST) r_open <= 1'b0;
            end
        end

    // ---- one arbitrary memory word: contents as seen from the AXI side ----------
    logic [WORD_W-1:0] f_word;               // taken from the free WDATA at the start
    always_ff @(posedge ACLK) if (!past) f_word <= WDATA[WORD_W-1:0];
    logic [DATA_W-1:0]   f_axi;              // data written over AXI
    logic [DATA_W/8-1:0] f_known = '0;       // bytes written at least once
    wire hit_w = w_hs && !outside(cw_a) && w_beat_a[MEM_ADDR_W-1:LANE_W] == f_word;
    wire hit_r = !outside(r_a) && r_beat_a[MEM_ADDR_W-1:LANE_W] == f_word;
    logic [DATA_W-1:0] known_bits;
    always_comb for (int i = 0; i < DATA_W/8; i++) known_bits[8*i +: 8] = {8{f_known[i]}};
    always_ff @(posedge ACLK)
        if (hit_w)
            for (int i = 0; i < DATA_W/8; i++)
                if (WSTRB[i]) begin f_axi[8*i +: 8] <= WDATA[8*i +: 8]; f_known[i] <= 1'b1; end

`ifdef MEM_MODEL
    // Memory reduced to the word f_word. RDATA is a free input here, so every
    // other word reads as any value at all, which covers more than the real memory
    // can do. Assumed: reading f_word returns its contents, and the output holds
    // while mem_en is low (generic_bram is proven to do both, see bram_formal.sv).
    logic [DATA_W-1:0] f_mem, q_f_mem;
    logic q_mem_en, q_mem_hit;
    always_ff @(posedge ACLK) begin
        q_mem_en  <= mem_en;
        q_mem_hit <= mem_en && !mem_we && mem_addr == f_word;
        q_f_mem   <= f_mem;
        if (mem_en && mem_we && mem_addr == f_word)
            for (int i = 0; i < DATA_W/8; i++)
                if (mem_wstrb[i]) f_mem[8*i +: 8] <= mem_wdata[8*i +: 8];
        if (past && !q_mem_en) assume (RDATA == q_rdata);
        if (past && q_mem_hit) assume (RDATA == q_f_mem);
        inv_mem: assert (((f_mem ^ f_axi) & known_bits) == '0);
    end
`endif

    // ---- assumptions about the master -------------------------------------------
    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn);                        // starts in reset
        // cp_*_EXIT_RESET
        if (!ARESETn || !past || !q_rst) assume (!AWVALID && !WVALID && !ARVALID);
        // cp_*_VALID_until_READY, cp_*_STABLE_*
        if (run && q_awv && !q_awr)
            assume (AWVALID && AWID == q_awid && AWADDR == q_awaddr && AWLEN == q_awlen
                    && AWSIZE == q_awsize && AWBURST == q_awburst);
        if (run && q_arv && !q_arr)
            assume (ARVALID && ARID == q_arid && ARADDR == q_araddr && ARLEN == q_arlen
                    && ARSIZE == q_arsize && ARBURST == q_arburst);
        if (run && q_wv && !q_wr)
            assume (WVALID && WDATA == q_wdata && WSTRB == q_wstrb);
        // cp_*_VALID_WRAP_BURST, VALID_LEN_FIXED, CORRECT_BURST_SIZE, BURST_TYPES,
        // ADDRESS_ALIGNMENT, BOUNDARY_4KB
        if (ARESETn && AWVALID) assume (legal(AWADDR, AWLEN, AWSIZE, AWBURST));
        if (ARESETn && ARVALID) assume (legal(ARADDR, ARLEN, ARSIZE, ARBURST));
    end

`ifdef CHECK
    // ---- (A) rules of the YosysHQ set -------------------------------------------
    always_ff @(posedge ACLK) begin
        if (run && q_bv && !q_br) begin
            ap_B_BVALID_until_BREADY: assert (BVALID);
            ap_B_STABLE_BID:          assert (BID == q_bid);
            ap_B_STABLE_BRESP:        assert (BRESP == q_bresp);
        end
        if (run && q_rv && !q_rr) begin
            ap_R_RVALID_until_RREADY: assert (RVALID);
            ap_R_STABLE_RID:          assert (RID == q_rid);
            ap_R_STABLE_RDATA:        assert (RDATA == q_rdata);
            ap_R_STABLE_RRESP:        assert (RRESP == q_rresp);
            ap_R_STABLE_RLAST:        assert (RLAST == q_rlast);
        end
        if (ARESETn && BVALID) begin
            ap_B_UNSUPPORTED_RESPONSE: assert (BRESP != 2'b01);
            // scoreboard: a response needs an accepted address with the same ID
            ap_data_integrity_out_of_order: assert (w_open && BID == w_i);
        end
        if (ARESETn && RVALID) ap_R_UNSUPPORTED_RESPONSE: assert (RRESP != 2'b01);
        // *_EXIT_RESET: low at every clock edge that sees reset, and at the first one after it.
        // Needs the asynchronous reset: a synchronous one is late by one edge.
        if (past && (!ARESETn || !q_rst)) begin
            ap_B_EXIT_RESET: assert (!BVALID);
            ap_R_EXIT_RESET: assert (!RVALID);
        end
    end

    // ---- (B) our own rules --------------------------------------------------------
    logic [1:0] idle_cnt;                    // cycles in a row lost by the slave
    wire slave_stalls = (AWVALID || ARVALID || w_open || r_open)
                     && !aw_hs && !w_hs && !b_hs && !ar_hs && !r_hs
                     && !(RVALID && !RREADY) && !(BVALID && !BREADY) && !(WREADY && !WVALID);
    always_ff @(posedge ACLK)
        if (!ARESETn || !slave_stalls) idle_cnt <= '0;
        else if (idle_cnt != 2'd3)     idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        if (aw_hs) my_one_outstanding_aw:  assert (!w_open && !r_open);
        if (ar_hs) my_one_outstanding_ar:  assert (!w_open && !r_open);
        // writes
        if (w_hs)  my_w_beat_belongs:      assert ((w_open || aw_hs) && cw_n <= 9'(cw_l));
        if (BVALID) begin
            my_b_after_last_beat:          assert (w_cnt == 9'(w_l) + 9'd1);
            my_bresp:                      assert (BRESP == (outside(w_a) ? 2'b10 : 2'b00));
        end
        // reads
        if (RVALID) begin
            my_r_beat_belongs:             assert (r_open && r_cnt <= 9'(r_l));
            my_rid:                        assert (RID == r_i);
            my_rlast_position:             assert (RLAST == (r_cnt == 9'(r_l)));
            my_rresp:                      assert (RRESP == (outside(r_a) ? 2'b10 : 2'b00));
            if (hit_r) my_read_data:       assert (((RDATA ^ f_axi) & known_bits) == '0);
        end
        // memory port
        my_mem_write_iff_w_beat:           assert ((mem_en && mem_we) == (w_hs && !outside(cw_a)));
        if (mem_en && mem_we) begin
            my_mem_write_addr:             assert (mem_addr == w_beat_a[MEM_ADDR_W-1:LANE_W]);
            my_mem_write_data:             assert (mem_wdata == WDATA && mem_wstrb == WSTRB);
        end
        // no deadlock: the slave itself never loses more than one cycle in a row
        my_progress:                       assert (idle_cnt <= 2'd1);
    end

    // ---- (C) RTL registers against the reference model ------------------------------
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        inv_wready: assert (WREADY == (state == WRITE));
        inv_bvalid: assert (BVALID == (state == BRSP));
        inv_awr:    assert (!AWREADY || (state == WRITE && AWVALID && !w_open));
        inv_arr:    assert (!ARREADY || (state == READ && ARVALID && !r_open));
        inv_rvalid: assert (RVALID == (state == READ && !ARREADY));
        inv_wopen:  assert (w_open == ((state == WRITE && !AWREADY) || state == BRSP));
        inv_ropen:  assert (r_open == RVALID);
        if (!w_open) inv_wcnt0: assert (w_cnt == '0);
        if (w_open)  inv_wleg:  assert (legal(w_a, w_l, w_s, w_b) && id == w_i && err == outside(w_a));
        if (r_open)  inv_rleg:  assert (legal(r_a, r_l, r_s, r_b) && id == r_i && err == outside(r_a));
        if (AWREADY) inv_awreg: assert (id == AWID && err == outside(AWADDR));
        if (ARREADY) inv_arreg: assert (id == ARID && err == outside(ARADDR) && size == ARSIZE
                         && beats == ARLEN && mask == ref_mask(ARLEN, ARSIZE, ARBURST)
                         && addr == ARADDR[MEM_ADDR_W-1:0]);
        if (state == WRITE)
            inv_w: assert (cw_n <= 9'(cw_l) && beats == cw_l - cw_n[7:0] && size == cw_s
                         && mask == ref_mask(cw_l, cw_s, cw_b)
                         && addr == ref_addr(cw_a, cw_l, cw_s, cw_b, cw_n));
        if (RVALID)
            inv_r: assert (r_cnt <= 9'(r_l) && beats == r_l - r_cnt[7:0] - 8'd1 && size == r_s
                         && mask == ref_mask(r_l, r_s, r_b)
                         && addr == ref_addr(r_a, r_l, r_s, r_b, r_cnt + 9'd1));
    end
`endif

`ifdef STRICT_WAIT
    // recommendation, not an AXI rule: READY within MAXWAIT cycles of VALID,
    // given that the master also answers within MAXWAIT cycles
    logic [7:0] c_aw, c_w, c_ar, c_b, c_r;
    always_ff @(posedge ACLK) begin
        c_aw <= (ARESETn && AWVALID && !AWREADY) ? c_aw + 8'd1 : '0;
        c_w  <= (ARESETn && WVALID  && !WREADY)  ? c_w  + 8'd1 : '0;
        c_ar <= (ARESETn && ARVALID && !ARREADY) ? c_ar + 8'd1 : '0;
        c_b  <= (ARESETn && BVALID  && !BREADY)  ? c_b  + 8'd1 : '0;
        c_r  <= (ARESETn && RVALID  && !RREADY)  ? c_r  + 8'd1 : '0;
        if (past && ARESETn) begin
            assume (!(BVALID && !BREADY && c_b == 8'(MAXWAIT)));
            assume (!(RVALID && !RREADY && c_r == 8'(MAXWAIT)));
`ifdef WAIT_AW
            ap_AW_READY_MAXWAIT: assert (!(AWVALID && !AWREADY && c_aw == 8'(MAXWAIT)));
`elsif WAIT_W
            ap_W_READY_MAXWAIT:  assert (!(WVALID  && !WREADY  && c_w  == 8'(MAXWAIT)));
`else
            ap_AR_READY_MAXWAIT: assert (!(ARVALID && !ARREADY && c_ar == 8'(MAXWAIT)));
`endif
        end
    end
`endif

`ifdef COVER
    // the interesting cases can really happen under the assumptions above
    logic seen_wr, seen_fixed, seen_part;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin seen_wr <= 1'b0; seen_part <= 1'b0; end
        else begin
            if (b_hs && BRESP == 2'b00 && w_l == 8'd3 && w_b == INCR) seen_wr <= 1'b1;
            if (w_hs && WSTRB != '1 && WSTRB != '0) seen_part <= 1'b1;
        end
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_incr_unaligned:  cover (b_hs && w_b == INCR && w_l == 8'd3 && w_a[2:0] == 3'd5 && w_s == 3'd3);
        wp_write_wrap:      cover (b_hs && w_b == WRAP && w_l == 8'd3 && w_a[4:0] == 5'd16 && w_s == 3'd3);
        wp_write_fixed:     cover (b_hs && w_b == FIXED && w_l == 8'd2);
        wp_read_wrap:       cover (r_hs && RLAST && r_b == WRAP && r_l == 8'd7 && r_a[5:0] == 6'd40);
        wp_read_narrow:     cover (r_hs && RLAST && r_b == INCR && r_l == 8'd7 && r_s == 3'd0);
        wp_write_slverr:    cover (b_hs && BRESP == 2'b10);
        wp_read_slverr:     cover (r_hs && RLAST && RRESP == 2'b10);
        wp_b_stalled:       cover (b_hs && q_bv && !q_br);
        wp_r_stalled:       cover (r_hs && q_rv && !q_rr && r_cnt == 9'd1);
        wp_w_paused:        cover (b_hs && seen_part && w_l != 0);
        wp_aw_beats_ar:     cover (aw_hs && ARVALID);
        wp_read_back:       cover (r_hs && RLAST && r_l == 8'd3 && seen_wr && hit_r && (&f_known)
                                   && f_axi == 64'h0123_4567_89ab_cdef);
    end
`endif
endmodule

bind axi4_mem_slave_bpi axi4_slave_formal #(
    .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .MEM_ADDR_W(MEM_ADDR_W), .BASE_ADDR(BASE_ADDR)
) u_formal (.state(state), .*);
