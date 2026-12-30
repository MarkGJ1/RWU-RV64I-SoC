// -----------------------------------------------------------------------------
// axi4_master_formal.sv : formal checker for axi4_master_bpi, bound into it
//
// Same layout as axi4_slave_formal.sv:
//   ap_* / cp_*  Rules of the YosysHQ AXI4 property set for a master
//                (VERIFY_AGENT_TYPE = SOURCE), rewritten as plain assertions.
//                ap_ = the master must do this, cp_ = we assume the slave does.
//                https://github.com/YosysHQ-GmbH/SVA-AXI4-FVIP, commit 250f1ff
//                Copyright (C) 2021 Diego Hernandez, Sandia Corporation (ISC)
//   my_*         Our own rules: does the BPI carry out the command it was given?
//   inv_*        Relations between the RTL's registers and this checker. They
//                are proven as well; induction needs them.
//
// Everything in my_* is stated against a model of the command built from the
// ports only: n beats of a command starting at c_a, cut into bursts.
//
// Assumed about the slave: B only after AW and the last W, R only after AR and
// no more beats than asked for, valid and payload held until ready.
// Assumed about the user: legal commands (see the header of the RTL). NOT assumed:
// that cmd_* and wr_* are held until ready, or that RLAST, BID, RID are right.
// -----------------------------------------------------------------------------
module axi4_master_formal #(
    parameter int              DATA_W = 64,
    parameter int              ADDR_W = 32,
    parameter int              ID_W   = 4,
    parameter int              LEN_W  = 16,
    parameter logic [ID_W-1:0] AXI_ID = '0,
    parameter logic [2:0]      PROT   = 3'b000,
    parameter logic [3:0]      CACHE  = 4'b0000
) (
    input logic ACLK, ARESETn,
    input logic cmd_valid, cmd_ready, cmd_we,
    input logic [ADDR_W-1:0]   cmd_addr,
    input logic [LEN_W-1:0]    cmd_len,
    input logic [2:0]          cmd_size,
    input logic [1:0]          cmd_burst,
    input logic wr_valid, wr_ready,
    input logic [DATA_W-1:0]   wr_data,
    input logic [DATA_W/8-1:0] wr_strb,
    input logic rd_valid, rd_ready, rd_err, rd_last,
    input logic [DATA_W-1:0]   rd_data,
    input logic rsp_valid, rsp_err,
    input logic AWVALID, AWREADY, WVALID, WREADY, WLAST, BVALID, BREADY,
    input logic ARVALID, ARREADY, RVALID, RREADY, RLAST,
    input logic [ID_W-1:0]     AWID, ARID, BID, RID,
    input logic [ADDR_W-1:0]   AWADDR, ARADDR,
    input logic [7:0]          AWLEN, ARLEN,
    input logic [2:0]          AWSIZE, ARSIZE, AWPROT, ARPROT,
    input logic [1:0]          AWBURST, ARBURST, BRESP, RRESP,
    input logic                AWLOCK, ARLOCK,
    input logic [3:0]          AWCACHE, ARCACHE, AWQOS, ARQOS, AWREGION, ARREGION,
    input logic [DATA_W-1:0]   WDATA, RDATA,
    input logic [DATA_W/8-1:0] WSTRB,
    // registers inside the BPI
    input logic [2:0]          state,
    input logic                is_write, err, more, wr_open, rd_open,
    input logic [ADDR_W-1:0]   addr,
    input logic [LEN_W-1:0]    left,
    input logic [2:0]          size,
    input logic [1:0]          burst,
    input logic [7:0]          len, beats
);
    localparam int LANE_W = $clog2(DATA_W/8);
    localparam int CNT_W  = LEN_W + 1;                 // counts 0 .. 2**LEN_W beats
    localparam logic [2:0] IDLE = 3'b000, CALC = 3'b001, WRITE = 3'b011,
                           BRSP = 3'b010, READ = 3'b101, DONE  = 3'b100;
    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;

    // ---- rules for one burst, straight from IHI0022H A3.4.1 ---------------------
    function automatic logic wrap_ok(input logic [ADDR_W-1:0] a, input logic [7:0] l,
                                     input logic [2:0] s, input logic [1:0] b);
        wrap_ok = b != WRAP || ((l == 8'd1 || l == 8'd3 || l == 8'd7 || l == 8'd15)
                                && (a[6:0] & ~(7'h7f << s)) == 7'h0);
    endfunction
    // first and last byte of an INCR burst in the same 4 KB page
    function automatic logic in_page(input logic [ADDR_W-1:0] a, input logic [7:0] l,
                                     input logic [2:0] s, input logic [1:0] b);
        logic [ADDR_W:0] last_a;
        last_a  = (((ADDR_W+1)'(a) >> s) + (ADDR_W+1)'(l)) << s;   // start of the last beat
        in_page = b != INCR || last_a[ADDR_W:12] == {1'b0, a[ADDR_W-1:12]};
    endfunction
    function automatic logic legal_cmd(input logic [ADDR_W-1:0] a, input logic [LEN_W-1:0] l,
                                       input logic [2:0] s, input logic [1:0] b);
        legal_cmd = b != 2'b11 && s <= 3'(LANE_W)
                 && (b == INCR || l <= LEN_W'(15)) && wrap_ok(a, l[7:0], s, b);
    endfunction

    // ---- what happened in the previous cycle --------------------------------------
    logic past = 1'b0;
    logic q_rst, q_awv, q_awr, q_wv, q_wr, q_bv, q_br, q_arv, q_arr, q_rv, q_rr, q_wlast, q_rlast;
    logic [ID_W-1:0] q_awid, q_arid, q_bid, q_rid;
    logic [ADDR_W-1:0] q_awaddr, q_araddr;
    logic [7:0] q_awlen, q_arlen;
    logic [2:0] q_awsize, q_arsize, q_awprot, q_arprot;
    logic [1:0] q_awburst, q_arburst, q_bresp, q_rresp;
    logic [12:0] q_awattr, q_arattr;
    logic [DATA_W-1:0] q_wdata, q_rdata;
    logic [DATA_W/8-1:0] q_wstrb;
    always_ff @(posedge ACLK) begin
        past <= 1'b1;  q_rst <= ARESETn;
        q_awv <= AWVALID; q_awr <= AWREADY; q_wv <= WVALID; q_wr <= WREADY;
        q_bv <= BVALID; q_br <= BREADY; q_arv <= ARVALID; q_arr <= ARREADY;
        q_rv <= RVALID; q_rr <= RREADY; q_wlast <= WLAST; q_rlast <= RLAST;
        q_awid <= AWID; q_arid <= ARID; q_bid <= BID; q_rid <= RID;
        q_awaddr <= AWADDR; q_araddr <= ARADDR; q_awlen <= AWLEN; q_arlen <= ARLEN;
        q_awsize <= AWSIZE; q_arsize <= ARSIZE; q_awburst <= AWBURST; q_arburst <= ARBURST;
        q_awprot <= AWPROT; q_arprot <= ARPROT;
        q_awattr <= {AWLOCK, AWCACHE, AWQOS, AWREGION};
        q_arattr <= {ARLOCK, ARCACHE, ARQOS, ARREGION};
        q_bresp <= BRESP; q_rresp <= RRESP; q_wdata <= WDATA; q_rdata <= RDATA;
        q_wstrb <= WSTRB;
    end
    wire run = past && q_rst && ARESETn;       // this cycle and the last one out of reset

    wire cmd_hs = cmd_valid && cmd_ready, wr_hs = wr_valid && wr_ready, rd_hs = rd_valid && rd_ready;
    wire aw_hs = AWVALID && AWREADY, w_hs = WVALID && WREADY, b_hs = BVALID && BREADY;
    wire ar_hs = ARVALID && ARREADY, r_hs = RVALID && RREADY;

    // ---- model of the command, from the ports only ----------------------------------
    logic              c_open;                 // command accepted, no response yet
    logic              c_we;
    logic [ADDR_W-1:0] c_a;
    logic [LEN_W-1:0]  c_l;
    logic [2:0]        c_s;
    logic [1:0]        c_b;
    logic              c_err;                  // an error response was seen
    logic [CNT_W-1:0]  n_done;                 // beats in finished bursts
    logic [CNT_W-1:0]  n_usr;                  // data items exchanged with the user
    logic [CNT_W-1:0]  n_w;                    // W beats accepted by the slave
    logic              a_done;                 // address of the current burst accepted
    logic [7:0]        a_len;

    wire [CNT_W-1:0] c_total = CNT_W'(c_l) + 1'b1;
    wire [CNT_W-1:0] n_left  = c_total - n_done;                 // beats still to be requested
    wire [CNT_W-1:0] b_usr   = n_usr - n_done;                   // the same, within this burst
    wire [CNT_W-1:0] b_w     = n_w - n_done;
    wire w_all    = a_done && b_w == CNT_W'(a_len) + 1'b1;       // whole write burst accepted
    wire r_end    = r_hs && a_done && b_usr == CNT_W'(a_len);    // last beat of a read burst

    // address of beat n_done of the command: where the next burst has to start
    wire [ADDR_W-1:0] next_a = (n_done == '0) ? c_a : ((c_a >> c_s) + ADDR_W'(n_done)) << c_s;

    always_ff @(posedge ACLK)
        if (!ARESETn) begin
            c_open <= 1'b0; a_done <= 1'b0;
            n_done <= '0; n_usr <= '0; n_w <= '0; c_err <= 1'b0;
        end else begin
            if (cmd_hs) begin
                c_open <= 1'b1; c_we <= cmd_we; c_a <= cmd_addr; c_l <= cmd_len;
                c_s <= cmd_size; c_b <= cmd_burst;
                n_done <= '0; n_usr <= '0; n_w <= '0; c_err <= 1'b0;
            end else begin
                if (rsp_valid)      c_open <= 1'b0;
                if (wr_hs || rd_hs) n_usr  <= n_usr + 1'b1;
                if (w_hs)           n_w    <= n_w + 1'b1;
                if ((b_hs && BRESP[1]) || (r_hs && RRESP[1])) c_err <= 1'b1;
                if (b_hs || r_end)  n_done <= n_done + CNT_W'(a_len) + 1'b1;
            end
            if (aw_hs)              begin a_done <= 1'b1; a_len <= AWLEN; end
            else if (ar_hs)         begin a_done <= 1'b1; a_len <= ARLEN; end
            else if (b_hs || r_end) a_done <= 1'b0;
        end

    // ---- one arbitrary write data item, taken from a free input at the start ----------
    logic [LEN_W-1:0]    f_n;                  // its number; the proof holds for all
    logic [DATA_W-1:0]   f_data;
    logic [DATA_W/8-1:0] f_strb;
    always_ff @(posedge ACLK) begin
        if (!past) f_n <= cmd_len;
        if (wr_hs && n_usr == CNT_W'(f_n)) begin f_data <= wr_data; f_strb <= wr_strb; end
    end

    // ---- assumptions ------------------------------------------------------------------
    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn);                            // starts in reset
        if (ARESETn && cmd_valid) assume (legal_cmd(cmd_addr, cmd_len, cmd_size, cmd_burst));
        // cp_B_EXIT_RESET, cp_R_EXIT_RESET
        if (!ARESETn || !past || !q_rst) assume (!BVALID && !RVALID);
        // cp_*_VALID_until_READY, cp_*_STABLE_*
        if (run && q_bv && !q_br) assume (BVALID && BID == q_bid && BRESP == q_bresp);
        if (run && q_rv && !q_rr)
            assume (RVALID && RID == q_rid && RDATA == q_rdata && RRESP == q_rresp && RLAST == q_rlast);
        // cp_*_UNSUPPORTED_RESPONSE: no EXOKAY, we never ask for exclusive access
        if (BVALID) assume (BRESP != 2'b01);
        if (RVALID) assume (RRESP != 2'b01);
        // a response belongs to a burst (A3.3.1)
        if (ARESETn && BVALID) assume (c_open && c_we && w_all);
        if (ARESETn && RVALID) assume (c_open && !c_we && a_done && b_usr <= CNT_W'(a_len));
    end

`ifdef CHECK
    // ---- (A) rules of the YosysHQ set ---------------------------------------------------
    always_ff @(posedge ACLK) begin
        if (run && q_awv && !q_awr) begin
            ap_AW_AWVALID_until_AWREADY: assert (AWVALID);
            ap_AW_STABLE_AWID:           assert (AWID == q_awid);
            ap_AW_STABLE_AWADDR:         assert (AWADDR == q_awaddr);
            ap_AW_STABLE_AWLEN:          assert (AWLEN == q_awlen);
            ap_AW_STABLE_AWSIZE:         assert (AWSIZE == q_awsize);
            ap_AW_STABLE_AWBURST:        assert (AWBURST == q_awburst);
            ap_AW_STABLE_AWPROT:         assert (AWPROT == q_awprot);
            ap_AW_STABLE_attributes:     assert ({AWLOCK, AWCACHE, AWQOS, AWREGION} == q_awattr);
        end
        if (run && q_arv && !q_arr) begin
            ap_AR_ARVALID_until_ARREADY: assert (ARVALID);
            ap_AR_STABLE_ARID:           assert (ARID == q_arid);
            ap_AR_STABLE_ARADDR:         assert (ARADDR == q_araddr);
            ap_AR_STABLE_ARLEN:          assert (ARLEN == q_arlen);
            ap_AR_STABLE_ARSIZE:         assert (ARSIZE == q_arsize);
            ap_AR_STABLE_ARBURST:        assert (ARBURST == q_arburst);
            ap_AR_STABLE_ARPROT:         assert (ARPROT == q_arprot);
            ap_AR_STABLE_attributes:     assert ({ARLOCK, ARCACHE, ARQOS, ARREGION} == q_arattr);
        end
        if (run && q_wv && !q_wr) begin
            ap_W_WVALID_until_WREADY:    assert (WVALID);
            ap_W_STABLE_WDATA:           assert (WDATA == q_wdata);
            ap_W_STABLE_WSTRB:           assert (WSTRB == q_wstrb);
            ap_W_STABLE_WLAST:           assert (WLAST == q_wlast);
        end
        if (ARESETn && AWVALID) begin
            ap_AW_BURST_TYPES:           assert (AWBURST != 2'b11);
            ap_AW_CORRECT_BURST_SIZE:    assert (AWSIZE <= 3'(LANE_W));
            ap_AW_VALID_LEN_FIXED:       assert (AWBURST != FIXED || AWLEN <= 8'd15);
            ap_AW_VALID_WRAP_BURST:      assert (wrap_ok(AWADDR, AWLEN, AWSIZE, AWBURST));
            ap_AW_AWADDR_BOUNDARY_4KB:   assert (in_page(AWADDR, AWLEN, AWSIZE, AWBURST));
        end
        if (ARESETn && ARVALID) begin
            ap_AR_BURST_TYPES:           assert (ARBURST != 2'b11);
            ap_AR_CORRECT_BURST_SIZE:    assert (ARSIZE <= 3'(LANE_W));
            ap_AR_VALID_LEN_FIXED:       assert (ARBURST != FIXED || ARLEN <= 8'd15);
            ap_AR_VALID_WRAP_BURST:      assert (wrap_ok(ARADDR, ARLEN, ARSIZE, ARBURST));
            ap_AR_ARADDR_BOUNDARY_4KB:   assert (in_page(ARADDR, ARLEN, ARSIZE, ARBURST));
        end
        // *_EXIT_RESET: low at every clock edge that sees reset, and at the first one after it
        if (past && (!ARESETn || !q_rst)) begin
            ap_AW_EXIT_RESET:            assert (!AWVALID);
            ap_W_EXIT_RESET:             assert (!WVALID);
            ap_AR_EXIT_RESET:            assert (!ARVALID);
        end
    end

    // ---- (B) our own rules -----------------------------------------------------------------
    logic [1:0] idle_cnt;                      // cycles in a row lost by the BPI itself
    wire waits_for_other = (cmd_ready && !cmd_valid) || AWVALID || ARVALID || WVALID
                        || (wr_ready && !wr_valid) || (BREADY && !BVALID)
                        || (rd_open && (!RVALID || !rd_ready));
    always_ff @(posedge ACLK)
        if (!ARESETn || waits_for_other || cmd_hs || wr_hs || b_hs || r_hs) idle_cnt <= '0;
        else if (idle_cnt != 2'd3) idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        // commands
        if (cmd_ready) my_one_command_at_a_time: assert (!c_open);
        // every burst: right start, right length, one at a time
        if (AWVALID || ARVALID) begin
            my_burst_belongs:          assert (c_open && !a_done && n_done <= CNT_W'(c_l)
                                               && AWVALID == c_we && ARVALID == !c_we);
            my_burst_start:            assert ((c_we ? AWADDR : ARADDR) == next_a);
            my_burst_size_type:        assert ((c_we ? AWSIZE : ARSIZE) == c_s
                                               && (c_we ? AWBURST : ARBURST) == c_b);
            my_burst_not_too_long:     assert (CNT_W'(c_we ? AWLEN : ARLEN) < n_left);
            // cut only where AXI forces it: 256 beats or the 4 KB page
            my_no_needless_split:      assert (CNT_W'(c_we ? AWLEN : ARLEN) + 1'b1 == n_left
                || (c_b == INCR && ((c_we ? AWLEN : ARLEN) == 8'd255
                    || !in_page(next_a, (c_we ? AWLEN : ARLEN) + 8'd1, c_s, INCR))));
        end
        my_fixed_attributes:           assert (AWID == AXI_ID && ARID == AXI_ID
            && AWPROT == PROT && ARPROT == PROT && AWCACHE == CACHE && ARCACHE == CACHE
            && {AWLOCK, AWQOS, AWREGION, ARLOCK, ARQOS, ARREGION} == '0);
        // write data
        if (WVALID) begin
            my_w_beat_belongs:         assert (c_open && c_we && n_w <= CNT_W'(c_l)
                                               && (AWVALID || a_done)
                                               && b_w <= CNT_W'(a_done ? a_len : AWLEN));
            my_wlast_position:         assert (WLAST == (b_w == CNT_W'(a_done ? a_len : AWLEN)));
            if (n_w == CNT_W'(f_n))
                my_w_data_in_order:    assert (WDATA == f_data && WSTRB == f_strb);
        end
        if (wr_hs) my_wr_item_wanted:  assert (c_open && c_we && n_usr <= CNT_W'(c_l));
        // W must not wait for AWREADY: the slave may want to see WVALID first (A3.3.1)
        if (AWVALID && !WVALID && b_usr <= CNT_W'(AWLEN))
            my_w_independent_of_aw:    assert (wr_ready);
        // read data: every R beat goes to the user in the same cycle, unchanged
        my_r_beat_reaches_user:        assert (rd_hs == r_hs);
        if (rd_valid) begin
            my_rd_item:                assert (RVALID && rd_data == RDATA && rd_err == RRESP[1]);
            my_rd_last:                assert (rd_last == (n_usr == CNT_W'(c_l)));
        end
        // response: once, after the last beat and the last B, with all errors collected
        if (rsp_valid) begin
            my_rsp_when_finished:      assert (c_open && !a_done && n_done == c_total && n_usr == c_total
                                               && (!c_we || n_w == c_total));
            my_rsp_err:                assert (rsp_err == c_err);
        end
        if (run && c_open && !a_done && n_done == c_total)
            my_rsp_at_once:            assert (rsp_valid);
        // no deadlock: the BPI itself never loses more than two cycles in a row
        my_progress:                   assert (idle_cnt <= 2'd2);
    end

    // ---- (C) RTL registers against the model ---------------------------------------------------
    wire in_burst = state == WRITE || state == BRSP || state == READ;
    wire [CNT_W-1:0] b_len = CNT_W'(len) + 1'b1;                 // beats in this burst
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        inv_state:  assert (state == IDLE || state == CALC || in_burst || state == DONE);
        inv_open:   assert (c_open == (state != IDLE));
        inv_ready:  assert (!cmd_ready || state == IDLE);
        if (state == IDLE) inv_idle: assert (!a_done);
        inv_rsp:    assert (rsp_valid == (state == DONE));
        inv_streams: assert ((!wr_open || state == WRITE) && rd_open == (state == READ)
                         && BREADY == (state == BRSP) && (!AWVALID || state == WRITE)
                         && (!WVALID || state == WRITE) && (!ARVALID || state == READ));
        if (c_open) begin
            inv_cmd:  assert (is_write == c_we && size == c_s && burst == c_b && err == c_err
                          && legal_cmd(c_a, c_l, c_s, c_b));
        end
        if (state == CALC || in_burst) begin
            inv_left: assert (n_done <= CNT_W'(c_l) && CNT_W'(left) == CNT_W'(c_l) - n_done);
            inv_addr: assert (addr == next_a && (c_b == INCR || n_done == '0));
        end
        if (state == CALC || state == DONE)
            inv_between: assert (!a_done && n_usr == n_done && (!c_we || n_w == n_done));
        if (state == DONE) inv_done: assert (n_done == c_total);
        if (in_burst) begin
            inv_len:  assert (LEN_W'(len) <= left && more == (LEN_W'(len) != left)
                          && in_page(addr, len, size, burst) && (!more || burst == INCR)
                          && (!more || len == 8'd255 || !in_page(addr, len + 8'd1, size, INCR)));
            if (a_done) inv_alen: assert (a_len == len);
            inv_dir:  assert (c_we == (state != READ));
        end
        if (state == READ)
            inv_read: assert (a_done == !ARVALID && b_usr < b_len && CNT_W'(beats) == b_len - 1'b1 - b_usr
                          && (a_done || b_usr == '0));
        if (state == WRITE)
            inv_write: assert (a_done == !AWVALID && b_usr == b_w + CNT_W'(WVALID)
                          && (wr_open ? (b_usr < b_len && CNT_W'(beats) == b_len - 1'b1 - b_usr)
                                      : b_usr == b_len)
                          && b_w <= b_len
                          && (AWVALID || WVALID || wr_open));
        if (state == BRSP)
            inv_brsp: assert (a_done && b_w == b_len && b_usr == b_len);
    end
`endif

`ifdef COVER
    // the interesting cases can really happen under the assumptions above
    logic [2:0] n_bursts;  logic seen_w_first, seen_err1;
    always_ff @(posedge ACLK)
        if (!ARESETn || cmd_hs) begin n_bursts <= '0; seen_w_first <= 1'b0; seen_err1 <= 1'b0; end
        else begin
            if (aw_hs || ar_hs) n_bursts <= n_bursts + 1'b1;
            if (w_hs && AWVALID && !AWREADY) seen_w_first <= 1'b1;
            if (b_hs && BRESP == 2'b10 && n_bursts == 1) seen_err1 <= 1'b1;
        end
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_wr_split_4k:     cover (rsp_valid && c_we && n_bursts == 2 && c_l == LEN_W'(3));
        wp_rd_split_4k:     cover (rsp_valid && !c_we && n_bursts == 2 && c_l == LEN_W'(3));
        wp_split_unaligned: cover (rsp_valid && c_we && n_bursts == 2 && c_a[LANE_W-1:0] == LANE_W'(1) && c_s == 3'(LANE_W));
        wp_len_256:         cover (aw_hs && AWLEN == 8'd255);
        wp_wr_wrap:         cover (rsp_valid && c_we && c_b == WRAP && c_l == LEN_W'(3));
        wp_rd_wrap:         cover (rsp_valid && !c_we && c_b == WRAP && c_l == LEN_W'(3));
        wp_wr_fixed:        cover (rsp_valid && c_we && c_b == FIXED && c_l == LEN_W'(2));
        wp_narrow:          cover (rsp_valid && c_we && c_s == 3'd0 && c_l == LEN_W'(3));
        wp_err_then_ok:     cover (rsp_valid && c_we && rsp_err && seen_err1 && n_bursts == 2);
        wp_w_before_aw:     cover (rsp_valid && c_we && seen_w_first);
        wp_w_stalled:       cover (w_hs && WLAST && q_wv && !q_wr && c_l == LEN_W'(2));
        wp_r_stalled:       cover (r_hs && rd_last && q_rv && !q_rr && c_l == LEN_W'(2));
        wp_page_of_max:     cover (ar_hs && ARADDR[11:0] == 12'h000 && ARLEN == 8'd255 && ARSIZE == 3'd2 && n_done != '0);
    end
`endif
endmodule

bind axi4_master_bpi axi4_master_formal #(
    .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .LEN_W(LEN_W),
    .AXI_ID(AXI_ID), .PROT(PROT), .CACHE(CACHE)
) u_formal (.state(state), .*);
