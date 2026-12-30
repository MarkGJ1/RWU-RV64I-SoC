// -----------------------------------------------------------------------------
// axil_xbar_rd_formal.sv : formal checker for the read path of the crossbar,
// bound into axil_xbar_rd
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
module axil_xbar_rd_formal #(
    parameter int N_M = 2, parameter int N_S = 3,
    parameter int ADDR_W = 32, parameter int DATA_W = 64,
    parameter logic [N_S*ADDR_W-1:0] SLAVE_BASE = '0,
    parameter logic [N_S*ADDR_W-1:0] SLAVE_MASK = '0,
    parameter bit REGISTER_PORTS = 1'b1
) (
    input logic ACLK, ARESETn,
    input logic [N_M-1:0]        s_ARVALID, s_ARREADY, s_RVALID, s_RREADY,
    input logic [N_M*ADDR_W-1:0] s_ARADDR,
    input logic [N_M*3-1:0]      s_ARPROT,
    input logic [N_M*DATA_W-1:0] s_RDATA,
    input logic [N_M*2-1:0]      s_RRESP,
    input logic [N_S-1:0]        m_ARVALID, m_ARREADY, m_RVALID, m_RREADY,
    input logic [N_S*ADDR_W-1:0] m_ARADDR,
    input logic [N_S*3-1:0]      m_ARPROT,
    input logic [N_S*DATA_W-1:0] m_RDATA,
    input logic [N_S*2-1:0]      m_RRESP,
    // registers and grants inside the crossbar
    input logic [N_M*2-1:0]               st,
    input logic [N_M*$clog2(N_S+1)-1:0]   sel,
    input logic [N_M-1:0]                 gnt,
    input logic [N_S-1:0]                 busy, win_v,
    input logic [N_S*((N_M > 1) ? $clog2(N_M) : 1)-1:0] rr, win_m,
    input logic [N_M-1:0]                 x_arvalid,
    input logic [N_M*ADDR_W-1:0]          x_araddr,
    input logic [N_M*3-1:0]               x_arprot,
    input logic [N_S-1:0]                 y_rvalid,
    input logic [N_S*DATA_W-1:0]          y_rdata,
    input logic [N_S*2-1:0]               y_rresp
);
    localparam int SW = $clog2(N_S + 1);
    localparam int MW = (N_M > 1) ? $clog2(N_M) : 1;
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
    logic [N_M-1:0] q_sarv, q_sarr, q_srv, q_srr;
    logic [N_S-1:0] q_marv, q_marr, q_mrv, q_mrr;
    logic [N_M*ADDR_W-1:0] q_sara;  logic [N_M*3-1:0] q_sarp;
    logic [N_M*DATA_W-1:0] q_srd;   logic [N_M*2-1:0] q_srs;
    logic [N_S*ADDR_W-1:0] q_mara;  logic [N_S*3-1:0] q_marp;
    logic [N_S*DATA_W-1:0] q_mrd;   logic [N_S*2-1:0] q_mrs;
    always_ff @(posedge ACLK) begin
        past <= 1'b1;  q_rst <= ARESETn;
        q_sarv <= s_ARVALID; q_sarr <= s_ARREADY; q_sara <= s_ARADDR; q_sarp <= s_ARPROT;
        q_srv <= s_RVALID; q_srr <= s_RREADY; q_srd <= s_RDATA; q_srs <= s_RRESP;
        q_marv <= m_ARVALID; q_marr <= m_ARREADY; q_mara <= m_ARADDR; q_marp <= m_ARPROT;
        q_mrv <= m_RVALID; q_mrr <= m_RREADY; q_mrd <= m_RDATA; q_mrs <= m_RRESP;
    end
    wire run = past && q_rst && ARESETn;

    wire [N_M-1:0] s_r_hs  = s_RVALID & s_RREADY;
    wire [N_S-1:0] m_ar_hs = m_ARVALID & m_ARREADY, m_r_hs = m_RVALID & m_RREADY;

    // ---- which master holds which slave (from the FSM registers)
    logic [N_S-1:0] owned, multi, own_xfer, own_resp, deliver;
    logic st_ok, rr_ok;
    always_comb begin
        owned = '0; multi = '0; own_xfer = '0; own_resp = '0; deliver = '0;
        st_ok = 1'b1;  rr_ok = 1'b1;
        for (int m = 0; m < N_M; m++) begin
            if (st[2*m +: 2] == 2'b10 || sel[SW*m +: SW] > NONE) st_ok = 1'b0;
            for (int s = 0; s < N_S; s++)
                if (st[2*m +: 2] != IDLE && sel[SW*m +: SW] == SW'(s)) begin
                    if (owned[s]) multi[s] = 1'b1;
                    owned[s] = 1'b1;
                    if (st[2*m +: 2] == XFER) own_xfer[s] = 1'b1; else own_resp[s] = 1'b1;
                    if (s_r_hs[m]) deliver[s] = 1'b1;
                end
        end
        for (int s = 0; s < N_S; s++) if (int'(rr[MW*s +: MW]) >= N_M) rr_ok = 1'b0;
    end

    // ---- model of each slave: AR accepted, R given (and what it was)
    logic [N_S-1:0] sl_ar, sl_r;
    logic [N_S*2-1:0] sl_resp;  logic [N_S*DATA_W-1:0] sl_data;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin sl_ar <= '0; sl_r <= '0; end
        else begin
            sl_ar <= (sl_ar | m_ar_hs) & ~deliver;
            sl_r  <= (sl_r  | m_r_hs)  & ~deliver;
            for (int s = 0; s < N_S; s++) if (m_r_hs[s]) begin
                sl_resp[2*s +: 2] <= m_RRESP[2*s +: 2];
                sl_data[DATA_W*s +: DATA_W] <= m_RDATA[DATA_W*s +: DATA_W];
            end
        end

    // ---- the watched master and its transactions
    logic [MW-1:0] f_m;  logic [2:0] f_k;             // from free inputs at the start
    always_ff @(posedge ACLK) if (!past) begin f_m <= s_ARADDR[MW-1:0]; f_k <= m_RDATA[2:0]; end
    logic [2:0] n_ar, n_r;                            // accepted AR, returned R
    logic [ADDR_W-1:0] c_a;  logic [2:0] c_p;
    wire [ADDR_W-1:0] i_a = s_ARADDR[ADDR_W*f_m +: ADDR_W];
    wire [2:0]        i_p = s_ARPROT[3*f_m +: 3];
    wire f_ar_hs = s_ARVALID[f_m] && s_ARREADY[f_m];
    wire f_r_hs  = s_r_hs[f_m];
    always_ff @(posedge ACLK)
        if (!ARESETn) begin n_ar <= '0; n_r <= '0; end
        else begin
            n_ar <= n_ar + 3'(f_ar_hs);  n_r <= n_r + 3'(f_r_hs);
            if (f_ar_hs && n_ar == f_k) begin c_a <= i_a; c_p <= i_p; end
        end
    wire cur = n_r == f_k;                            // the watched read is the oldest one
    // without port registers the request is still at the input until it is forwarded
    wire [ADDR_W-1:0] v_a = (n_ar == n_r) ? i_a : c_a;
    wire [2:0]        v_p = (n_ar == n_r) ? i_p : c_p;

    wire [1:0]    f_st  = st[2*f_m +: 2];
    wire [SW-1:0] f_sel = sel[SW*f_m +: SW];
    wire f_xarv = x_arvalid[f_m];
    wire [ADDR_W-1:0] f_xa = x_araddr[ADDR_W*f_m +: ADDR_W];
    wire f_ard = f_st == RESP;
    wire [1:0]        f_rresp = s_RRESP[2*f_m +: 2];
    wire [DATA_W-1:0] f_rdata = s_RDATA[DATA_W*f_m +: DATA_W];

    // ---- assumptions
    logic as_stable, as_noexok;
    always_comb begin
        as_stable = 1'b1;  as_noexok = 1'b1;
        for (int m = 0; m < N_M; m++)
            if (q_sarv[m] && !q_sarr[m] && !(s_ARVALID[m] && s_ARADDR[ADDR_W*m +: ADDR_W] == q_sara[ADDR_W*m +: ADDR_W]
                && s_ARPROT[3*m +: 3] == q_sarp[3*m +: 3])) as_stable = 1'b0;
        for (int s = 0; s < N_S; s++) begin
            if (q_mrv[s] && !q_mrr[s] && !(m_RVALID[s] && m_RRESP[2*s +: 2] == q_mrs[2*s +: 2]
                && m_RDATA[DATA_W*s +: DATA_W] == q_mrd[DATA_W*s +: DATA_W])) as_stable = 1'b0;
            if (m_RVALID[s] && m_RRESP[2*s +: 2] == 2'b01) as_noexok = 1'b0;
        end
    end
    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn && int'(s_ARADDR[MW-1:0]) < N_M);
        if (!ARESETn || !past || !q_rst) assume (s_ARVALID == '0 && m_RVALID == '0);
        if (run) assume (as_stable);
        assume (as_noexok);
        if (ARESETn) assume ((m_RVALID & ~(sl_ar & ~sl_r)) == '0);
    end

`ifdef CHECK
    // ---- (A) AXI rules, all ports at once
    logic ok_mar, ok_sr;
    always_comb begin
        ok_mar = 1'b1; ok_sr = 1'b1;
        for (int s = 0; s < N_S; s++)
            if (q_marv[s] && !q_marr[s] && !(m_ARVALID[s] && m_ARADDR[ADDR_W*s +: ADDR_W] == q_mara[ADDR_W*s +: ADDR_W]
                && m_ARPROT[3*s +: 3] == q_marp[3*s +: 3])) ok_mar = 1'b0;
        for (int m = 0; m < N_M; m++)
            if (q_srv[m] && !q_srr[m] && !(s_RVALID[m] && s_RRESP[2*m +: 2] == q_srs[2*m +: 2]
                && s_RDATA[DATA_W*m +: DATA_W] == q_srd[DATA_W*m +: DATA_W])) ok_sr = 1'b0;
    end
    always_ff @(posedge ACLK) begin
        if (run) begin
            ap_AR_valid_and_payload_stable: assert (ok_mar);
            ap_R_valid_and_payload_stable:  assert (ok_sr);
        end
        if (past && (!ARESETn || !q_rst))
            ap_EXIT_RESET:                  assert (m_ARVALID == '0 && s_RVALID == '0);
        if (ARESETn && past && s_RVALID[f_m]) begin
            ap_R_UNSUPPORTED_RESPONSE:      assert (f_rresp != 2'b01);
            ap_R_after_AR:                  assert (n_ar != n_r);
        end
    end

    // ---- (B) our own rules (loops are evaluated here, the front end wants plain assertions)
    logic ok_ar_payload, ok_r_from_slave, ok_r_data;
    always_comb begin
        ok_ar_payload = 1'b1; ok_r_from_slave = 1'b1; ok_r_data = 1'b1;
        for (int s = 0; s < N_S; s++) begin
            if (f_sel == SW'(s) && m_ARVALID[s]
                && !(m_ARADDR[ADDR_W*s +: ADDR_W] == v_a && m_ARPROT[3*s +: 3] == v_p)) ok_ar_payload = 1'b0;
            // data and response come from the addressed slave, after it took AR
            if (route(v_a) == SW'(s)
                && !(f_sel == SW'(s) && sl_ar[s]
                     && (sl_r[s] ? (f_rresp == sl_resp[2*s +: 2] && f_rdata == sl_data[DATA_W*s +: DATA_W])
                                 : (!REGISTER_PORTS && m_RVALID[s] && f_rresp == m_RRESP[2*s +: 2]
                                    && f_rdata == m_RDATA[DATA_W*s +: DATA_W]))))
                ok_r_from_slave = 1'b0;
            if (REGISTER_PORTS && sl_r[s] && (y_rresp[2*s +: 2] != sl_resp[2*s +: 2]
                || y_rdata[DATA_W*s +: DATA_W] != sl_data[DATA_W*s +: DATA_W])) ok_r_data = 1'b0;
        end
    end

    // fairness: grants of the wanted slave to others while the watched master waits
    logic [MW:0] lost;
    wire f_want = f_st == IDLE && f_xarv;
    wire [SW-1:0] f_dst = route(f_xa);
    logic f_dst_win, f_dst_busy, f_rival;  logic [MW-1:0] f_dst_who, f_dst_rr;
    always_comb begin
        f_dst_win = 1'b0; f_dst_busy = 1'b0; f_dst_who = '0; f_dst_rr = '0; f_rival = 1'b0;
        for (int s = 0; s < N_S; s++) if (f_dst == SW'(s)) begin
            f_dst_win = win_v[s]; f_dst_busy = busy[s]; f_dst_who = win_m[MW*s +: MW]; f_dst_rr = rr[MW*s +: MW];
        end
        for (int m = 0; m < N_M; m++)
            if (m != int'(f_m) && st[2*m +: 2] == IDLE && x_arvalid[m] && route(x_araddr[ADDR_W*m +: ADDR_W]) == f_dst)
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

    // cycles in a row in which the watched read is held up by the crossbar itself
    logic f_waits, f_moves;  logic [1:0] idle_cnt;
    always_comb begin
        f_waits = 1'b0;  f_moves = f_r_hs || gnt[f_m];
        if (f_st == IDLE) f_waits = !f_xarv || (f_dst != NONE && (f_dst_busy || f_rival));
        for (int s = 0; s < N_S; s++) if (f_sel == SW'(s)) begin
            if (f_st == XFER && m_ARVALID[s] && !m_ARREADY[s]) f_waits = 1'b1;
            if (f_st == RESP && !sl_r[s] && !m_RVALID[s]) f_waits = 1'b1;
            if (f_st != IDLE && (m_ar_hs[s] || m_r_hs[s])) f_moves = 1'b1;
        end
        if (s_RVALID[f_m] && !s_RREADY[f_m]) f_waits = 1'b1;
    end
    always_ff @(posedge ACLK)
        if (!ARESETn || f_waits || f_moves) idle_cnt <= '0;
        else if (idle_cnt != 2'd3) idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        // a slave port only shows the request of exactly one master
        my_request_has_one_owner:  assert ((m_ARVALID & ~own_xfer) == '0 && multi == '0);
        my_one_read_per_slave:     assert ((m_ARVALID & sl_ar) == '0);
        // the watched read: right slave, right payload
        if (f_st != IDLE && cur) begin
            my_route:              assert (f_sel == route(v_a));
            my_ar_payload:         assert (ok_ar_payload);
        end
        // its response: the slave's own answer, or DECERR with data 0 if no slave has the address
        if (s_RVALID[f_m] && cur) begin
            my_decerr_if_unmapped: assert (route(v_a) != NONE || (f_rresp == 2'b11 && f_rdata == '0));
            my_r_from_slave:       assert (ok_r_from_slave);
        end
        // arbitration
        if (f_want && (f_dst == NONE || (!f_dst_busy && !f_rival)))
            my_granted_if_free:    assert (gnt[f_m]);
        if (f_want && f_dst != NONE && !f_dst_busy)
            my_free_slave_is_used: assert (f_dst_win);
        my_round_robin:            assert (int'(lost) <= N_M - 1);
        my_busy_means_in_use:      assert (busy == owned);
        my_progress:               assert (idle_cnt <= 2'd1);
    end

    // ---- (C) registers against the model
    always_ff @(posedge ACLK) if (past) inv_master: assert (int'(f_m) < N_M);
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        inv_ranges: assert (st_ok && rr_ok);
        inv_slaves: assert (sl_ar == own_resp && (sl_r & ~own_resp) == '0);
        if (REGISTER_PORTS) inv_r_skid: assert (y_rvalid == sl_r && m_RREADY == '1);
        else                inv_no_skid: assert (sl_r == '0);
        inv_r_data: assert (ok_r_data);
        inv_ar_count: assert (3'(n_ar - n_r) == 3'(f_ard) + (REGISTER_PORTS ? 3'(f_xarv) + 3'(!s_ARREADY[f_m]) : 3'd0));
        if (REGISTER_PORTS) inv_skid: assert (f_xarv || s_ARREADY[f_m]);
        if (f_st == XFER) inv_sel: assert (f_xarv && f_sel == route(f_xa));
        if (REGISTER_PORTS && f_xarv && f_k == n_r + 3'(f_ard))
            inv_ar_head: assert (f_xa == c_a && x_arprot[3*f_m +: 3] == c_p);
        if (idle_cnt != '0) inv_idle: assert (f_st == RESP);      // only the DECERR answer takes a cycle
        if (f_want && f_dst != NONE) inv_fair: assert (int'(lost) + int'(ahead) <= N_M - 1);
    end
    if (REGISTER_PORTS) begin : g_second              // second entry of the skid buffers
        for (genvar m = 0; m < N_M; m++) begin : g
            always_ff @(posedge ACLK) if (ARESETn && past && f_m == MW'(m))
                if (!s_ARREADY[m] && f_k == n_r + 3'(f_ard) + 3'd1)
                    inv_ar_second: assert (g_s[m].u_ar.g_skid.skid_data == {c_p, c_a});
        end
    end
`endif

`ifdef COVER
    logic seen_both, seen_dual;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin seen_both <= 1'b0; seen_dual <= 1'b0; end
        else begin
            if (st[1:0] == IDLE && st[3:2] == IDLE && (&x_arvalid[1:0]) && (^gnt[1:0])) seen_both <= 1'b1;
            if (m_ARVALID[0] && m_ARVALID[1]) seen_dual <= 1'b1;
        end
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_ok:           cover (f_r_hs && f_rresp == 2'b00 && f_rdata == DATA_W'(32'h1234_5678) && n_r == 3'd1);
        wp_decerr:       cover (f_r_hs && cur && route(c_a) == NONE);
        wp_slverr:       cover (f_r_hs && f_rresp == 2'b10);
        wp_contention:   cover (seen_both && f_r_hs && n_r == 3'd1);
        wp_parallel:     cover (seen_dual && (&s_r_hs[1:0]));
        wp_three_inside: cover (3'(n_ar - n_r) == 3'd3);
    end
`endif
endmodule

bind axil_xbar_rd axil_xbar_rd_formal #(
    .N_M(N_M), .N_S(N_S), .ADDR_W(ADDR_W), .DATA_W(DATA_W),
    .SLAVE_BASE(SLAVE_BASE), .SLAVE_MASK(SLAVE_MASK), .REGISTER_PORTS(REGISTER_PORTS)
) u_formal (.*);
