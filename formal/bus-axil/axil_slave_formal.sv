// -----------------------------------------------------------------------------
// axil_slave_formal.sv : formal checker for axil_slave_bpi, bound into it
//
//   ap_*   slave-side rules of the YosysHQ AXI4 property set, as plain assertions
//          (https://github.com/YosysHQ-GmbH/SVA-AXI4-FVIP, commit 250f1ff,
//          Copyright (C) 2021 Diego Hernandez, Sandia Corporation, ISC)
//   my_*   our own rules: does every access reach the peripheral once, unchanged?
//   inv_*  relations between RTL registers and this checker, needed by induction
//
// Assumed about the master: valid and payload held until ready, low in reset.
// reg_rdata and reg_err are free inputs, so any peripheral is covered.
// -----------------------------------------------------------------------------
module axil_slave_formal #(
    parameter int DATA_W  = 64,
    parameter int ADDR_W  = 32,
    parameter int MAXWAIT = 16
) (
    input logic ACLK, ARESETn,
    input logic AWVALID, AWREADY, WVALID, WREADY, BVALID, BREADY,
    input logic ARVALID, ARREADY, RVALID, RREADY,
    input logic [ADDR_W-1:0]   AWADDR, ARADDR, reg_addr,
    input logic [DATA_W-1:0]   WDATA, RDATA, reg_wdata, reg_rdata,
    input logic [DATA_W/8-1:0] WSTRB, reg_wstrb,
    input logic [1:0]          BRESP, RRESP,
    input logic                reg_we, reg_re, reg_err,
    input logic [1:0]          state,
    input logic                is_write
);
    localparam logic [1:0] IDLE = 2'b00, ACCEPT = 2'b01, EXEC = 2'b11, REPLY = 2'b10;

    // ---- previous cycle
    logic past = 1'b0;
    logic q_rst, q_awv, q_awr, q_wv, q_wr, q_bv, q_br, q_arv, q_arr, q_rv, q_rr;
    logic [ADDR_W-1:0] q_awaddr, q_araddr;
    logic [DATA_W-1:0] q_wdata, q_rdata;
    logic [DATA_W/8-1:0] q_wstrb;
    logic [1:0] q_bresp, q_rresp;
    always_ff @(posedge ACLK) begin
        past <= 1'b1; q_rst <= ARESETn;
        q_awv <= AWVALID; q_awr <= AWREADY; q_wv <= WVALID; q_wr <= WREADY;
        q_bv <= BVALID; q_br <= BREADY; q_arv <= ARVALID; q_arr <= ARREADY;
        q_rv <= RVALID; q_rr <= RREADY;
        q_awaddr <= AWADDR; q_araddr <= ARADDR; q_wdata <= WDATA; q_wstrb <= WSTRB;
        q_rdata <= RDATA; q_bresp <= BRESP; q_rresp <= RRESP;
    end
    wire run = past && q_rst && ARESETn;
    wire aw_hs = AWVALID && AWREADY, w_hs = WVALID && WREADY, b_hs = BVALID && BREADY;
    wire ar_hs = ARVALID && ARREADY, r_hs = RVALID && RREADY;

    // ---- model: what was accepted, and what the peripheral answered
    logic aw_open, w_open, ar_open, acc_done, acc_err;
    logic [ADDR_W-1:0] m_aw, m_ar;
    logic [DATA_W-1:0] m_wd, m_rd;
    logic [DATA_W/8-1:0] m_ws;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin aw_open <= 1'b0; w_open <= 1'b0; ar_open <= 1'b0; acc_done <= 1'b0; end
        else begin
            if (aw_hs) begin aw_open <= 1'b1; m_aw <= AWADDR; end else if (b_hs) aw_open <= 1'b0;
            if (w_hs)  begin w_open  <= 1'b1; m_wd <= WDATA; m_ws <= WSTRB; end
            else if (b_hs) w_open <= 1'b0;
            if (ar_hs) begin ar_open <= 1'b1; m_ar <= ARADDR; end else if (r_hs) ar_open <= 1'b0;
            if (reg_we || reg_re) begin acc_done <= 1'b1; acc_err <= reg_err; m_rd <= reg_rdata; end
            else if (b_hs || r_hs) acc_done <= 1'b0;
        end

    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn);
        if (!ARESETn || !past || !q_rst) assume (!AWVALID && !WVALID && !ARVALID);
        if (run && q_awv && !q_awr) assume (AWVALID && AWADDR == q_awaddr);
        if (run && q_wv  && !q_wr)  assume (WVALID && WDATA == q_wdata && WSTRB == q_wstrb);
        if (run && q_arv && !q_arr) assume (ARVALID && ARADDR == q_araddr);
    end

`ifdef CHECK
    always_ff @(posedge ACLK) begin
        if (run && q_bv && !q_br) begin
            ap_B_BVALID_until_BREADY:  assert (BVALID);
            ap_B_STABLE_BRESP:         assert (BRESP == q_bresp);
        end
        if (run && q_rv && !q_rr) begin
            ap_R_RVALID_until_RREADY:  assert (RVALID);
            ap_R_STABLE_RDATA:         assert (RDATA == q_rdata);
            ap_R_STABLE_RRESP:         assert (RRESP == q_rresp);
        end
        if (past && ARESETn && BVALID) ap_B_UNSUPPORTED_RESPONSE: assert (BRESP != 2'b01);
        if (past && ARESETn && RVALID) ap_R_UNSUPPORTED_RESPONSE: assert (RRESP != 2'b01);
        if (past && (!ARESETn || !q_rst)) begin
            ap_B_EXIT_RESET:           assert (!BVALID);
            ap_R_EXIT_RESET:           assert (!RVALID);
            my_no_access_in_reset:     assert (!reg_we && !reg_re);
        end
    end

    logic [1:0] idle_cnt;                      // cycles in a row lost by the slave itself
    wire waits = (BVALID && !BREADY) || (RVALID && !RREADY)
              || (state == IDLE && !ARVALID && !(AWVALID && WVALID));
    always_ff @(posedge ACLK)
        if (!ARESETn || waits || aw_hs || w_hs || ar_hs || b_hs || r_hs || reg_we || reg_re) idle_cnt <= '0;
        else if (idle_cnt != 2'd3) idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        if (aw_hs || w_hs || ar_hs)
            my_one_at_a_time:          assert (!aw_open && !w_open && !ar_open);
        my_no_double_access:           assert (!(reg_we && reg_re));
        if (reg_we) begin
            my_write_once:             assert (aw_open && w_open && !acc_done);
            my_write_payload:          assert (reg_addr == m_aw && reg_wdata == m_wd && reg_wstrb == m_ws);
        end
        if (reg_re) begin
            my_read_once:              assert (ar_open && !acc_done);
            my_read_addr:              assert (reg_addr == m_ar);
        end
        if (BVALID) my_b_after_access: assert (aw_open && w_open && acc_done && BRESP == {acc_err, 1'b0});
        if (RVALID) my_r_after_access: assert (ar_open && acc_done && RRESP == {acc_err, 1'b0}
                                               && RDATA == m_rd);
        my_progress:                   assert (idle_cnt <= 2'd1);

        inv_ready: assert (AWREADY == (state == ACCEPT && is_write) && WREADY == AWREADY
                        && ARREADY == (state == ACCEPT && !is_write));
        inv_acc:   assert (reg_we == (state == EXEC && is_write) && reg_re == (state == EXEC && !is_write));
        inv_rsp:   assert (BVALID == (state == REPLY && is_write) && RVALID == (state == REPLY && !is_write));
        inv_req:   assert (state != ACCEPT || (is_write ? (AWVALID && WVALID) : ARVALID));
        inv_open:  assert (aw_open == (state[1] && is_write) && w_open == aw_open
                        && ar_open == (state[1] && !is_write) && acc_done == (state == REPLY));
    end
`endif

`ifdef STRICT_WAIT
    // recommendation, not an AXI rule: READY within MAXWAIT cycles of VALID,
    // given that the master takes every response within MAXWAIT cycles
    logic [7:0] c_aw, c_ar, c_b, c_r;
    always_ff @(posedge ACLK) begin
        c_aw <= (ARESETn && AWVALID && !AWREADY) ? c_aw + 8'd1 : '0;
        c_ar <= (ARESETn && ARVALID && !ARREADY) ? c_ar + 8'd1 : '0;
        c_b  <= (ARESETn && BVALID  && !BREADY)  ? c_b  + 8'd1 : '0;
        c_r  <= (ARESETn && RVALID  && !RREADY)  ? c_r  + 8'd1 : '0;
        if (past && ARESETn) begin
            assume (!(BVALID && !BREADY && c_b == 8'(MAXWAIT)));
            assume (!(RVALID && !RREADY && c_r == 8'(MAXWAIT)));
`ifdef WAIT_AW
            ap_AW_READY_MAXWAIT: assert (!(AWVALID && !AWREADY && c_aw == 8'(MAXWAIT)));
`else
            // responses taken at once, so only back-to-back writes can delay a read
            assume (BREADY && RREADY);
            ap_AR_READY_MAXWAIT: assert (!(ARVALID && !ARREADY && c_ar == 8'(MAXWAIT)));
`endif
        end
    end
`endif

`ifdef AR_SERVED
    // writes win in IDLE. A read still gets its turn if the next AW comes at least one
    // cycle after a B handshake, which axil_xbar and axil_master_bpi guarantee.
    logic [7:0] w_ar;
    always_ff @(posedge ACLK) begin
        w_ar <= (ARESETn && ARVALID && !ARREADY) ? w_ar + 8'd1 : '0;
        if (run && q_bv && q_br) assume (!AWVALID);
        assume (BREADY && RREADY);                               // responses taken at once
        if (ARESETn && past) my_read_is_served: assert (w_ar <= 8'd8);
    end
`endif

`ifdef COVER
    logic seen_w_alone;
    always_ff @(posedge ACLK)
        if (!ARESETn || b_hs) seen_w_alone <= 1'b0;
        else if (WVALID && !AWVALID) seen_w_alone <= 1'b1;
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_write:       cover (b_hs && BRESP == 2'b00);
        wp_write_err:   cover (b_hs && BRESP == 2'b10);
        wp_read:        cover (r_hs && RRESP == 2'b00 && RDATA == DATA_W'(32'h1234_5678));
        wp_read_err:    cover (r_hs && RRESP == 2'b10);
        wp_b_stalled:   cover (b_hs && q_bv && !q_br);
        wp_r_stalled:   cover (r_hs && q_rv && !q_rr);
        wp_write_first: cover (aw_hs && ARVALID);
        wp_w_before_aw: cover (b_hs && seen_w_alone);
    end
`endif
endmodule

bind axil_slave_bpi axil_slave_formal #(.DATA_W(DATA_W), .ADDR_W(ADDR_W)) u_formal (.state(state), .*);
