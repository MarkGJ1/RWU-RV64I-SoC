// -----------------------------------------------------------------------------
// axil_xbar_wr_formal.sv : formal checker for the write path of the crossbar,
// bound into axil_xbar_wr
//
//   ap_*   rules of the YosysHQ AXI4 property set, as plain assertions, on both
//          sides of the crossbar (source: see axil_slave_formal.sv)
//   my_*   our own rules: routing, payload, responses, arbitration, progress
//   inv_*  relations between RTL registers and this checker, needed by induction
//
// Watched: one arbitrary master f_m and one arbitrary transaction number f_k of
// it (numbers count modulo 8, more than can ever be inside). f_m and f_k are free,
// so what is proven for them holds for every master and every transaction.
//
// Assumed: masters and slaves hold valid and payload until ready and keep valid
// low in reset; a slave answers only what it was asked. Masters may issue
// several requests without waiting for the responses.
// -----------------------------------------------------------------------------
module axil_xbar_wr_formal #(
    parameter int N_M = 2, parameter int N_S = 3,
    parameter int ADDR_W = 32, parameter int DATA_W = 64,
    parameter logic [N_S*ADDR_W-1:0] SLAVE_BASE = '0,
    parameter logic [N_S*ADDR_W-1:0] SLAVE_MASK = '0,
    parameter bit REGISTER_PORTS = 1'b1
) (
    input logic ACLK, ARESETn,
    input logic [N_M-1:0]            s_AWVALID, s_AWREADY, s_WVALID, s_WREADY, s_BVALID, s_BREADY,
    input logic [N_M*ADDR_W-1:0]     s_AWADDR,
    input logic [N_M*3-1:0]          s_AWPROT,
    input logic [N_M*DATA_W-1:0]     s_WDATA,
    input logic [N_M*(DATA_W/8)-1:0] s_WSTRB,
    input logic [N_M*2-1:0]          s_BRESP,
    input logic [N_S-1:0]            m_AWVALID, m_AWREADY, m_WVALID, m_WREADY, m_BVALID, m_BREADY,
    input logic [N_S*ADDR_W-1:0]     m_AWADDR,
    input logic [N_S*3-1:0]          m_AWPROT,
    input logic [N_S*DATA_W-1:0]     m_WDATA,
    input logic [N_S*(DATA_W/8)-1:0] m_WSTRB,
    input logic [N_S*2-1:0]          m_BRESP,
    // registers and grants inside the crossbar
    input logic [N_M*2-1:0]               st,
    input logic [N_M*$clog2(N_S+1)-1:0]   sel,
    input logic [N_M-1:0]                 aw_done, w_done, gnt,
    input logic [N_S-1:0]                 busy, win_v,
    input logic [N_S*((N_M > 1) ? $clog2(N_M) : 1)-1:0] rr, win_m,
    input logic [N_M-1:0]                 x_awvalid, x_wvalid,
    input logic [N_M*ADDR_W-1:0]          x_awaddr,
    input logic [N_M*3-1:0]               x_awprot,
    input logic [N_M*DATA_W-1:0]          x_wdata,
    input logic [N_M*(DATA_W/8)-1:0]      x_wstrb,
    input logic [N_S-1:0]                 y_bvalid,
    input logic [N_S*2-1:0]               y_bresp
);
    localparam int SW = $clog2(N_S + 1);
    localparam int MW = (N_M > 1) ? $clog2(N_M) : 1;
    localparam int BW = DATA_W/8;
    localparam logic [1:0] IDLE = 2'b00, XFER = 2'b01, RESP = 2'b11;
    localparam logic [SW-1:0] NONE = SW'(N_S);

    // the address map, written independently of the RTL: lowest matching window
    function automatic logic [SW-1:0] route(input logic [ADDR_W-1:0] a);
        logic found;
        found = 1'b0;  route = NONE;
        for (int s = 0; s < N_S; s++)
            if (!found && ((a ^ SLAVE_BASE[s*ADDR_W +: ADDR_W]) & SLAVE_MASK[s*ADDR_W +: ADDR_W]) == '0) begin
                found = 1'b1;  route = SW'(s);
            end
    endfunction

    // ---- previous cycle
    logic past = 1'b0;
    logic q_rst;
    logic [N_M-1:0] q_sawv, q_sawr, q_swv, q_swr, q_sbv, q_sbr;
    logic [N_S-1:0] q_mawv, q_mawr, q_mwv, q_mwr, q_mbv, q_mbr;
    logic [N_M*ADDR_W-1:0] q_sawa;  logic [N_M*3-1:0] q_sawp;
    logic [N_M*DATA_W-1:0] q_swd;   logic [N_M*BW-1:0] q_sws;  logic [N_M*2-1:0] q_sbresp;
    logic [N_S*ADDR_W-1:0] q_mawa;  logic [N_S*3-1:0] q_mawp;
    logic [N_S*DATA_W-1:0] q_mwd;   logic [N_S*BW-1:0] q_mws;  logic [N_S*2-1:0] q_mbresp;
    always_ff @(posedge ACLK) begin
        past <= 1'b1;  q_rst <= ARESETn;
        q_sawv <= s_AWVALID; q_sawr <= s_AWREADY; q_sawa <= s_AWADDR; q_sawp <= s_AWPROT;
        q_swv <= s_WVALID; q_swr <= s_WREADY; q_swd <= s_WDATA; q_sws <= s_WSTRB;
        q_sbv <= s_BVALID; q_sbr <= s_BREADY; q_sbresp <= s_BRESP;
        q_mawv <= m_AWVALID; q_mawr <= m_AWREADY; q_mawa <= m_AWADDR; q_mawp <= m_AWPROT;
        q_mwv <= m_WVALID; q_mwr <= m_WREADY; q_mwd <= m_WDATA; q_mws <= m_WSTRB;
        q_mbv <= m_BVALID; q_mbr <= m_BREADY; q_mbresp <= m_BRESP;
    end
    wire run = past && q_rst && ARESETn;

    wire [N_M-1:0] s_b_hs  = s_BVALID & s_BREADY;
    wire [N_S-1:0] m_aw_hs = m_AWVALID & m_AWREADY, m_w_hs = m_WVALID & m_WREADY;
    wire [N_S-1:0] m_b_hs  = m_BVALID & m_BREADY;

    // ---- which master holds which slave (from the FSM registers)
    logic [N_S-1:0] owned, multi, own_xfer, own_resp, own_awd, own_wd, deliver;
    logic st_ok, rr_ok;
    always_comb begin
        owned = '0; multi = '0; own_xfer = '0; own_resp = '0; own_awd = '0; own_wd = '0; deliver = '0;
        st_ok = 1'b1;  rr_ok = 1'b1;
        for (int m = 0; m < N_M; m++) begin
            if (st[2*m +: 2] == 2'b10 || sel[SW*m +: SW] > NONE) st_ok = 1'b0;
            if (st[2*m +: 2] == XFER && aw_done[m] && w_done[m]) st_ok = 1'b0;
            for (int s = 0; s < N_S; s++)
                if (st[2*m +: 2] != IDLE && sel[SW*m +: SW] == SW'(s)) begin
                    if (owned[s]) multi[s] = 1'b1;
                    owned[s] = 1'b1;
                    if (st[2*m +: 2] == XFER) begin
                        own_xfer[s] = 1'b1; own_awd[s] = aw_done[m]; own_wd[s] = w_done[m];
                    end else begin
                        own_resp[s] = 1'b1; own_awd[s] = 1'b1; own_wd[s] = 1'b1;
                    end
                    if (s_b_hs[m]) deliver[s] = 1'b1;
                end
        end
        for (int s = 0; s < N_S; s++) if (int'(rr[MW*s +: MW]) >= N_M) rr_ok = 1'b0;
    end

    // ---- model of each slave: what it has accepted and answered in the open write
    logic [N_S-1:0] sl_aw, sl_w, sl_b;
    logic [N_S*2-1:0] sl_resp;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin sl_aw <= '0; sl_w <= '0; sl_b <= '0; end
        else begin
            sl_aw <= (sl_aw | m_aw_hs) & ~deliver;
            sl_w  <= (sl_w  | m_w_hs)  & ~deliver;
            sl_b  <= (sl_b  | m_b_hs)  & ~deliver;
            for (int s = 0; s < N_S; s++) if (m_b_hs[s]) sl_resp[2*s +: 2] <= m_BRESP[2*s +: 2];
        end

    // ---- the watched master and its transactions
    logic [MW-1:0] f_m;  logic [2:0] f_k;             // from free inputs at the start
    always_ff @(posedge ACLK) if (!past) begin f_m <= s_AWADDR[MW-1:0]; f_k <= s_WDATA[2:0]; end
    logic [2:0] n_aw, n_w, n_b;                       // accepted AW, accepted W, returned B
    logic [ADDR_W-1:0] c_a;  logic [2:0] c_p;  logic [DATA_W-1:0] c_d;  logic [BW-1:0] c_s;
    wire [ADDR_W-1:0] i_a = s_AWADDR[ADDR_W*f_m +: ADDR_W];
    wire [2:0]        i_p = s_AWPROT[3*f_m +: 3];
    wire [DATA_W-1:0] i_d = s_WDATA[DATA_W*f_m +: DATA_W];
    wire [BW-1:0]     i_s = s_WSTRB[BW*f_m +: BW];
    wire f_aw_hs = s_AWVALID[f_m] && s_AWREADY[f_m];
    wire f_w_hs  = s_WVALID[f_m]  && s_WREADY[f_m];
    wire f_b_hs  = s_b_hs[f_m];
    always_ff @(posedge ACLK)
        if (!ARESETn) begin n_aw <= '0; n_w <= '0; n_b <= '0; end
        else begin
            n_aw <= n_aw + 3'(f_aw_hs);  n_w <= n_w + 3'(f_w_hs);  n_b <= n_b + 3'(f_b_hs);
            if (f_aw_hs && n_aw == f_k) begin c_a <= i_a; c_p <= i_p; end
            if (f_w_hs  && n_w  == f_k) begin c_d <= i_d; c_s <= i_s; end
        end
    wire cur = n_b == f_k;                            // the watched write is the oldest one
    // without port registers the request is still at the input until it is forwarded
    wire [ADDR_W-1:0] v_a = (n_aw == n_b) ? i_a : c_a;
    wire [2:0]        v_p = (n_aw == n_b) ? i_p : c_p;
    wire [DATA_W-1:0] v_d = (n_w == n_b) ? i_d : c_d;
    wire [BW-1:0]     v_s = (n_w == n_b) ? i_s : c_s;

    wire [1:0]    f_st  = st[2*f_m +: 2];
    wire [SW-1:0] f_sel = sel[SW*f_m +: SW];
    wire          f_map = f_sel != NONE;
    wire f_xawv = x_awvalid[f_m], f_xwv = x_wvalid[f_m];
    wire [ADDR_W-1:0] f_xa = x_awaddr[ADDR_W*f_m +: ADDR_W];
    wire f_awd = f_st == RESP || (f_st == XFER && aw_done[f_m]);
    wire f_wd  = f_st == RESP || (f_st == XFER && w_done[f_m]);

    // ---- assumptions
    logic as_stable;
    always_comb begin
        as_stable = 1'b1;
        for (int m = 0; m < N_M; m++) begin
            if (q_sawv[m] && !q_sawr[m] && !(s_AWVALID[m] && s_AWADDR[ADDR_W*m +: ADDR_W] == q_sawa[ADDR_W*m +: ADDR_W]
                && s_AWPROT[3*m +: 3] == q_sawp[3*m +: 3])) as_stable = 1'b0;
            if (q_swv[m] && !q_swr[m] && !(s_WVALID[m] && s_WDATA[DATA_W*m +: DATA_W] == q_swd[DATA_W*m +: DATA_W]
                && s_WSTRB[BW*m +: BW] == q_sws[BW*m +: BW])) as_stable = 1'b0;
        end
        for (int s = 0; s < N_S; s++)
            if (q_mbv[s] && !q_mbr[s] && !(m_BVALID[s] && m_BRESP[2*s +: 2] == q_mbresp[2*s +: 2])) as_stable = 1'b0;
    end
    logic as_noexok;
    always_comb begin
        as_noexok = 1'b1;
        for (int s = 0; s < N_S; s++) if (m_BVALID[s] && m_BRESP[2*s +: 2] == 2'b01) as_noexok = 1'b0;
    end
    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn && int'(s_AWADDR[MW-1:0]) < N_M);
        if (!ARESETn || !past || !q_rst) assume (s_AWVALID == '0 && s_WVALID == '0 && m_BVALID == '0);
        if (run) assume (as_stable);
        assume (as_noexok);
        if (ARESETn) assume ((m_BVALID & ~(sl_aw & sl_w & ~sl_b)) == '0);
    end

`ifdef CHECK
    // ---- (A) AXI rules, all ports at once
    logic ok_maw, ok_mw, ok_sb;
    always_comb begin
        ok_maw = 1'b1; ok_mw = 1'b1; ok_sb = 1'b1;
        for (int s = 0; s < N_S; s++) begin
            if (q_mawv[s] && !q_mawr[s] && !(m_AWVALID[s] && m_AWADDR[ADDR_W*s +: ADDR_W] == q_mawa[ADDR_W*s +: ADDR_W]
                && m_AWPROT[3*s +: 3] == q_mawp[3*s +: 3])) ok_maw = 1'b0;
            if (q_mwv[s] && !q_mwr[s] && !(m_WVALID[s] && m_WDATA[DATA_W*s +: DATA_W] == q_mwd[DATA_W*s +: DATA_W]
                && m_WSTRB[BW*s +: BW] == q_mws[BW*s +: BW])) ok_mw = 1'b0;
        end
        for (int m = 0; m < N_M; m++)
            if (q_sbv[m] && !q_sbr[m] && !(s_BVALID[m] && s_BRESP[2*m +: 2] == q_sbresp[2*m +: 2])) ok_sb = 1'b0;
    end
    always_ff @(posedge ACLK) begin
        if (run) begin
            ap_AW_valid_and_payload_stable: assert (ok_maw);
            ap_W_valid_and_payload_stable:  assert (ok_mw);
            ap_B_valid_and_payload_stable:  assert (ok_sb);
        end
        if (past && (!ARESETn || !q_rst))
            ap_EXIT_RESET:                  assert (m_AWVALID == '0 && m_WVALID == '0 && s_BVALID == '0);
        if (ARESETn && past && s_BVALID[f_m]) begin
            ap_B_UNSUPPORTED_RESPONSE:      assert (s_BRESP[2*f_m +: 2] != 2'b01);
            ap_B_after_AW_and_W:            assert (n_aw != n_b && n_w != n_b);
        end
    end

    // ---- (B) our own rules (loops are evaluated here, the front end wants plain assertions)
    logic ok_aw_payload, ok_w_payload, ok_b_from_slave, ok_b_data;
    always_comb begin
        ok_aw_payload = 1'b1; ok_w_payload = 1'b1; ok_b_from_slave = 1'b1; ok_b_data = 1'b1;
        for (int s = 0; s < N_S; s++) begin
            // the slave chosen for the watched write gets its address, prot, data, strobes
            if (f_sel == SW'(s) && m_AWVALID[s]
                && !(m_AWADDR[ADDR_W*s +: ADDR_W] == v_a && m_AWPROT[3*s +: 3] == v_p)) ok_aw_payload = 1'b0;
            if (f_sel == SW'(s) && m_WVALID[s]
                && !(m_WDATA[DATA_W*s +: DATA_W] == v_d && m_WSTRB[BW*s +: BW] == v_s)) ok_w_payload = 1'b0;
            // a response belongs to the addressed slave, after it took AW and W
            if (route(v_a) == SW'(s)
                && !(f_sel == SW'(s) && sl_aw[s] && sl_w[s]
                     && (sl_b[s] ? s_BRESP[2*f_m +: 2] == sl_resp[2*s +: 2]
                                 : (!REGISTER_PORTS && m_BVALID[s] && s_BRESP[2*f_m +: 2] == m_BRESP[2*s +: 2]))))
                ok_b_from_slave = 1'b0;
            if (REGISTER_PORTS && sl_b[s] && y_bresp[2*s +: 2] != sl_resp[2*s +: 2]) ok_b_data = 1'b0;
        end
    end

    // fairness: grants of the wanted slave to others while the watched master waits
    logic [MW:0] lost;
    wire f_want = f_st == IDLE && f_xawv;
    wire [SW-1:0] f_dst = route(f_xa);
    logic f_dst_win, f_dst_busy, f_rival;  logic [MW-1:0] f_dst_who, f_dst_rr;
    always_comb begin
        f_dst_win = 1'b0; f_dst_busy = 1'b0; f_dst_who = '0; f_dst_rr = '0; f_rival = 1'b0;
        for (int s = 0; s < N_S; s++) if (f_dst == SW'(s)) begin
            f_dst_win = win_v[s]; f_dst_busy = busy[s]; f_dst_who = win_m[MW*s +: MW]; f_dst_rr = rr[MW*s +: MW];
        end
        for (int m = 0; m < N_M; m++)
            if (m != int'(f_m) && st[2*m +: 2] == IDLE && x_awvalid[m] && route(x_awaddr[ADDR_W*m +: ADDR_W]) == f_dst)
                f_rival = 1'b1;
    end
    always_ff @(posedge ACLK)
        if (!ARESETn || !f_want || gnt[f_m]) lost <= '0;
        else if (f_dst_win) lost <= lost + 1'b1;
    // how many masters come before f_m in the round robin order
    logic [MW:0] ahead;
    always_comb begin
        ahead = (f_m > f_dst_rr) ? (MW+1)'(f_m) - (MW+1)'(f_dst_rr) - 1'b1
                                 : (MW+1)'(f_m) + (MW+1)'(N_M) - (MW+1)'(f_dst_rr) - 1'b1;
    end

    // cycles in a row in which the watched write is held up by the crossbar itself
    logic f_waits;  logic [1:0] idle_cnt;
    always_comb begin
        f_waits = 1'b0;
        if (f_st == IDLE) f_waits = !f_xawv || (f_dst != NONE && (f_dst_busy || f_rival));
        for (int s = 0; s < N_S; s++) if (f_sel == SW'(s)) begin
            if (f_st == XFER && ((m_AWVALID[s] && !m_AWREADY[s]) || (m_WVALID[s] && !m_WREADY[s]))) f_waits = 1'b1;
            if (f_st == RESP && !sl_b[s] && !m_BVALID[s]) f_waits = 1'b1;
        end
        if (f_st == XFER && !w_done[f_m] && !f_xwv) f_waits = 1'b1;
        if (s_BVALID[f_m] && !s_BREADY[f_m]) f_waits = 1'b1;
    end
    logic f_moves;                                    // a handshake of the watched master's write
    always_comb begin
        f_moves = f_b_hs || gnt[f_m];
        for (int s = 0; s < N_S; s++) if (f_st != IDLE && f_sel == SW'(s))
            if (m_aw_hs[s] || m_w_hs[s] || m_b_hs[s]) f_moves = 1'b1;
    end
    always_ff @(posedge ACLK)
        if (!ARESETn || f_waits || f_moves) idle_cnt <= '0;
        else if (idle_cnt != 2'd3) idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        // a slave port only shows the request of exactly one master
        my_request_has_one_owner:  assert (((m_AWVALID | m_WVALID) & ~own_xfer) == '0 && multi == '0);
        my_one_write_per_slave:    assert ((m_AWVALID & sl_aw) == '0 && (m_WVALID & sl_w) == '0);
        // the watched write: right slave, right payload
        if (f_st != IDLE && cur) begin
            my_route:              assert (f_sel == route(v_a));
            my_aw_payload:         assert (ok_aw_payload);
            my_w_payload:          assert (ok_w_payload);
        end
        // its response: the slave's own answer, or DECERR if no slave has the address
        if (s_BVALID[f_m] && cur) begin
            my_decerr_if_unmapped: assert (route(v_a) != NONE || s_BRESP[2*f_m +: 2] == 2'b11);
            my_b_from_slave:       assert (ok_b_from_slave);
        end
        // arbitration
        if (f_want && (f_dst == NONE || (!f_dst_busy && !f_rival)))
            my_granted_if_free:    assert (gnt[f_m]);
        if (f_want && f_dst != NONE && !f_dst_busy)
            my_free_slave_is_used: assert (f_dst_win);
        my_round_robin:            assert (int'(lost) <= N_M - 1);
        my_busy_means_in_use:      assert (busy == owned);
        my_progress:               assert (idle_cnt <= 2'd1);
        // a slave sees no new AW in the cycle after its B handshake (see my_read_is_served)
        if (run) my_gap_after_b:   assert ((m_AWVALID & q_mbv & q_mbr) == '0);
    end

    // ---- (C) registers against the model
    always_ff @(posedge ACLK) if (past) inv_master: assert (int'(f_m) < N_M);
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        inv_ranges: assert (st_ok && rr_ok);
        inv_slaves: assert (sl_aw == own_awd && sl_w == own_wd && (sl_b & ~own_resp) == '0);
        if (REGISTER_PORTS) inv_b_skid: assert (y_bvalid == sl_b && m_BREADY == '1);
        else                inv_no_skid: assert (sl_b == '0);
        inv_b_data: assert (ok_b_data);
        inv_aw_count: assert (3'(n_aw - n_b) == 3'(f_awd) + (REGISTER_PORTS ? 3'(f_xawv) + 3'(!s_AWREADY[f_m]) : 3'd0));
        inv_w_count:  assert (3'(n_w  - n_b) == 3'(f_wd)  + (REGISTER_PORTS ? 3'(f_xwv)  + 3'(!s_WREADY[f_m])  : 3'd0));
        if (REGISTER_PORTS) inv_skid: assert ((f_xawv || s_AWREADY[f_m]) && (f_xwv || s_WREADY[f_m]));
        if (f_st == XFER && !f_awd) inv_sel: assert (f_xawv && f_sel == route(f_xa));
        if (REGISTER_PORTS && f_xawv && f_k == n_b + 3'(f_awd))
            inv_aw_head: assert (f_xa == c_a && x_awprot[3*f_m +: 3] == c_p);
        if (REGISTER_PORTS && f_xwv && f_k == n_b + 3'(f_wd))
            inv_w_head:  assert (x_wdata[DATA_W*f_m +: DATA_W] == c_d && x_wstrb[BW*f_m +: BW] == c_s);
        if (idle_cnt != '0) inv_idle: assert (f_st == RESP);      // only the DECERR answer takes a cycle
        if (f_want && f_dst != NONE) inv_fair: assert (int'(lost) + int'(ahead) <= N_M - 1);
    end
    if (REGISTER_PORTS) begin : g_second              // second entry of the skid buffers
        for (genvar m = 0; m < N_M; m++) begin : g
            always_ff @(posedge ACLK) if (ARESETn && past && f_m == MW'(m)) begin
                if (!s_AWREADY[m] && f_k == n_b + 3'(f_awd) + 3'd1)
                    inv_aw_second: assert (g_s[m].u_aw.g_skid.skid_data == {c_p, c_a});
                if (!s_WREADY[m] && f_k == n_b + 3'(f_wd) + 3'd1)
                    inv_w_second:  assert (g_s[m].u_w.g_skid.skid_data == {c_s, c_d});
            end
        end
    end
`endif

`ifdef COVER
    logic seen_both, seen_wfirst, seen_dual;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin seen_both <= 1'b0; seen_wfirst <= 1'b0; seen_dual <= 1'b0; end
        else begin
            if (st[1:0] == IDLE && st[3:2] == IDLE && (&x_awvalid[1:0]) && (^gnt[1:0])) seen_both <= 1'b1;
            if ((m_w_hs & ~sl_aw & ~m_aw_hs) != '0) seen_wfirst <= 1'b1;
            if (m_AWVALID[0] && m_AWVALID[1]) seen_dual <= 1'b1;
        end
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_ok:          cover (f_b_hs && s_BRESP[2*f_m +: 2] == 2'b00 && n_b == 3'd1);
        wp_decerr:      cover (f_b_hs && s_BRESP[2*f_m +: 2] == 2'b11 && cur && route(c_a) == NONE);
        wp_slverr:      cover (f_b_hs && s_BRESP[2*f_m +: 2] == 2'b10);
        wp_contention:  cover (seen_both && f_b_hs && n_b == 3'd1);
        wp_parallel:    cover (seen_dual && (&s_b_hs[1:0]));
        wp_w_first:     cover (seen_wfirst && f_b_hs);
        wp_three_inside: cover (3'(n_aw - n_b) == 3'd3);
    end
`endif
endmodule

bind axil_xbar_wr axil_xbar_wr_formal #(
    .N_M(N_M), .N_S(N_S), .ADDR_W(ADDR_W), .DATA_W(DATA_W),
    .SLAVE_BASE(SLAVE_BASE), .SLAVE_MASK(SLAVE_MASK), .REGISTER_PORTS(REGISTER_PORTS)
) u_formal (.*);
