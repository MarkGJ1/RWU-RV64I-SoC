// -----------------------------------------------------------------------------
// axil_master_formal.sv : formal checker for axil_master_bpi, bound into it
// (prefixes ap_, my_, inv_ and the source of the ap_ rules: see axil_slave_formal.sv)
//
// Assumed about the slave: B only after AW and W, R only after AR, valid and
// payload held until ready. NOT assumed: that cmd_* is held until cmd_ready.
// -----------------------------------------------------------------------------
module axil_master_formal #(
    parameter int         DATA_W = 64,
    parameter int         ADDR_W = 32,
    parameter logic [2:0] PROT   = 3'b000
) (
    input logic ACLK, ARESETn,
    input logic cmd_valid, cmd_ready, cmd_we, rsp_valid, rsp_err,
    input logic [ADDR_W-1:0]   cmd_addr, AWADDR, ARADDR,
    input logic [DATA_W-1:0]   cmd_wdata, rsp_rdata, WDATA, RDATA,
    input logic [DATA_W/8-1:0] cmd_wstrb, WSTRB,
    input logic AWVALID, AWREADY, WVALID, WREADY, BVALID, BREADY,
    input logic ARVALID, ARREADY, RVALID, RREADY,
    input logic [2:0]          AWPROT, ARPROT,
    input logic [1:0]          BRESP, RRESP,
    input logic [1:0]          state,
    input logic                is_write
);
    localparam logic [1:0] IDLE = 2'b00, REQ = 2'b01, RESP = 2'b11, DONE = 2'b10;

    logic past = 1'b0;
    logic q_rst, q_awv, q_awr, q_wv, q_wr, q_bv, q_br, q_arv, q_arr, q_rv, q_rr;
    logic [ADDR_W-1:0] q_awaddr, q_araddr;
    logic [DATA_W-1:0] q_wdata, q_rdata;
    logic [DATA_W/8-1:0] q_wstrb;
    logic [2:0] q_awprot, q_arprot;
    logic [1:0] q_bresp, q_rresp;
    always_ff @(posedge ACLK) begin
        past <= 1'b1; q_rst <= ARESETn;
        q_awv <= AWVALID; q_awr <= AWREADY; q_wv <= WVALID; q_wr <= WREADY;
        q_bv <= BVALID; q_br <= BREADY; q_arv <= ARVALID; q_arr <= ARREADY;
        q_rv <= RVALID; q_rr <= RREADY;
        q_awaddr <= AWADDR; q_araddr <= ARADDR; q_wdata <= WDATA; q_wstrb <= WSTRB;
        q_awprot <= AWPROT; q_arprot <= ARPROT;
        q_rdata <= RDATA; q_bresp <= BRESP; q_rresp <= RRESP;
    end
    wire run = past && q_rst && ARESETn;
    wire cmd_hs = cmd_valid && cmd_ready;
    wire aw_hs = AWVALID && AWREADY, w_hs = WVALID && WREADY, b_hs = BVALID && BREADY;
    wire ar_hs = ARVALID && ARREADY, r_hs = RVALID && RREADY;

    // ---- model of the command, from the ports only
    logic c_open, c_we, aw_done, w_done, ar_done, answered, c_err;
    logic [ADDR_W-1:0] c_a;
    logic [DATA_W-1:0] c_d, c_rd;
    logic [DATA_W/8-1:0] c_s;
    always_ff @(posedge ACLK)
        if (!ARESETn) begin
            c_open <= 1'b0; aw_done <= 1'b0; w_done <= 1'b0; ar_done <= 1'b0; answered <= 1'b0;
        end else if (cmd_hs) begin
            c_open <= 1'b1; c_we <= cmd_we; c_a <= cmd_addr; c_d <= cmd_wdata; c_s <= cmd_wstrb;
            aw_done <= 1'b0; w_done <= 1'b0; ar_done <= 1'b0; answered <= 1'b0;
        end else begin
            if (rsp_valid) c_open <= 1'b0;
            if (aw_hs) aw_done <= 1'b1;
            if (w_hs)  w_done  <= 1'b1;
            if (ar_hs) ar_done <= 1'b1;
            if (b_hs) begin answered <= 1'b1; c_err <= BRESP[1]; end
            if (r_hs) begin answered <= 1'b1; c_err <= RRESP[1]; c_rd <= RDATA; end
        end

    always_ff @(posedge ACLK) begin
        if (!past) assume (!ARESETn);
        if (!ARESETn || !past || !q_rst) assume (!BVALID && !RVALID);
        if (run && q_bv && !q_br) assume (BVALID && BRESP == q_bresp);
        if (run && q_rv && !q_rr) assume (RVALID && RDATA == q_rdata && RRESP == q_rresp);
        if (ARESETn && BVALID) assume (c_open && c_we && aw_done && w_done && !answered);
        if (ARESETn && RVALID) assume (c_open && !c_we && ar_done && !answered);
    end

`ifdef CHECK
    always_ff @(posedge ACLK) begin
        if (run && q_awv && !q_awr) begin
            ap_AW_AWVALID_until_AWREADY: assert (AWVALID);
            ap_AW_STABLE_AWADDR:         assert (AWADDR == q_awaddr);
            ap_AW_STABLE_AWPROT:         assert (AWPROT == q_awprot);
        end
        if (run && q_wv && !q_wr) begin
            ap_W_WVALID_until_WREADY:    assert (WVALID);
            ap_W_STABLE_WDATA:           assert (WDATA == q_wdata);
            ap_W_STABLE_WSTRB:           assert (WSTRB == q_wstrb);
        end
        if (run && q_arv && !q_arr) begin
            ap_AR_ARVALID_until_ARREADY: assert (ARVALID);
            ap_AR_STABLE_ARADDR:         assert (ARADDR == q_araddr);
            ap_AR_STABLE_ARPROT:         assert (ARPROT == q_arprot);
        end
        if (past && (!ARESETn || !q_rst)) begin
            ap_AW_EXIT_RESET:            assert (!AWVALID);
            ap_W_EXIT_RESET:             assert (!WVALID);
            ap_AR_EXIT_RESET:            assert (!ARVALID);
        end
    end

    logic [1:0] idle_cnt;                      // cycles in a row lost by the BPI itself
    wire waits = (cmd_ready && !cmd_valid) || AWVALID || WVALID || ARVALID
              || (BREADY && !BVALID) || (RREADY && !RVALID);
    always_ff @(posedge ACLK)
        if (!ARESETn || waits || cmd_hs || b_hs || r_hs) idle_cnt <= '0;
        else if (idle_cnt != 2'd3) idle_cnt <= idle_cnt + 2'd1;

    always_ff @(posedge ACLK) if (ARESETn && past) begin
        if (cmd_ready) my_one_command_at_a_time: assert (!c_open);
        // each channel is offered from the first cycle until its own handshake, so
        // no channel waits for the READY of another one (A3.3.1)
        my_aw_offered:  assert (AWVALID == (c_open && c_we && !aw_done));
        my_w_offered:   assert (WVALID  == (c_open && c_we && !w_done));
        my_ar_offered:  assert (ARVALID == (c_open && !c_we && !ar_done));
        if (AWVALID) my_aw_payload: assert (AWADDR == c_a && AWPROT == PROT);
        if (WVALID)  my_w_payload:  assert (WDATA == c_d && WSTRB == c_s);
        if (ARVALID) my_ar_payload: assert (ARADDR == c_a && ARPROT == PROT);
        // one response per command, in the cycle after B or R
        my_rsp_when_answered:       assert (rsp_valid == (c_open && answered));
        if (rsp_valid) begin
            my_rsp_err:             assert (rsp_err == c_err);
            if (!c_we) my_rsp_data: assert (rsp_rdata == c_rd);
        end
        my_progress:                assert (idle_cnt <= 2'd1);

        inv_state: assert (c_open == (state != IDLE) && (!c_open || c_we == is_write)
                        && (!cmd_ready || state == IDLE) && rsp_valid == (state == DONE));
        inv_req:   assert (state != REQ || AWVALID || WVALID || ARVALID);
        inv_resp:  assert (BREADY == (state == RESP && is_write) && RREADY == (state == RESP && !is_write));
        if (state == REQ || state == RESP) inv_ans: assert (!answered);
        if (state == RESP) inv_done: assert (is_write ? (aw_done && w_done) : ar_done);
    end
`endif

`ifdef COVER
    always_ff @(posedge ACLK) if (ARESETn && past) begin
        wp_write:      cover (rsp_valid && c_we && !rsp_err);
        wp_write_err:  cover (rsp_valid && c_we && rsp_err);
        wp_read:       cover (rsp_valid && !c_we && !rsp_err && rsp_rdata == DATA_W'(32'h1234_5678));
        wp_read_err:   cover (rsp_valid && !c_we && rsp_err);
        wp_aw_first:   cover (w_hs && aw_done);
        wp_w_first:    cover (aw_hs && w_done);
        wp_b_late:     cover (b_hs && c_we && run && !q_bv && q_br && !q_awv && !q_wv);
        wp_cmd_waits:  cover (cmd_valid && !cmd_ready && rsp_valid);
    end
`endif
endmodule

bind axil_master_bpi axil_master_formal #(.DATA_W(DATA_W), .ADDR_W(ADDR_W), .PROT(PROT))
    u_formal (.state(state), .*);
