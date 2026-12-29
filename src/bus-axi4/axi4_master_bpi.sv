`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// axi4_master_bpi.sv : generic full AXI4 burst master BPI
//
// Turns one command (address, number of beats, read or write) into one or more
// legal AXI4 bursts. It knows nothing about the memory behind the link, so the
// QSPI, fetch and D-side links can each use a copy with a small adapter.
//
//  * One outstanding burst. Reads and writes share one FSM, one address
//    register and one beat counter to save area.
//  * Cummings/Chambers "4-always-block" style:
//      (1) state register   (2) next-state logic (always_comb)
//      (3) next-output logic (always_comb)   (4) output register
//    plus one datapath block (command, burst length, beat counter, write data).
//  * No combinatorial path from an AXI input to an AXI output. All AXI outputs
//    are registers, except RREADY, which follows rd_ready.
//  * Asynchronous, active-low reset (ARESETn). Only the FSM and the handshake
//    outputs are reset. Payload registers are don't care while VALID is low.
//
// AXI4 coverage (IHI0022H)
//   Bursts     INCR, FIXED and WRAP, all sizes up to the bus width
//   Splitting  an INCR command is cut at 256 beats and at every 4 KB boundary.
//              FIXED and WRAP commands are always sent as a single burst.
//   Unaligned  an INCR or FIXED start address may be unaligned. If an INCR
//              command is split, all later bursts are aligned.
//   IDs        constant AXI_ID. BID / RID are not checked: with one burst
//              outstanding there is nothing to tell apart.
//   RLAST      not used: the length comes from ARLEN, both must agree
//   AxLOCK, AxQOS, AxREGION tied to 0; AxPROT, AxCACHE are parameters
//
// User interface, single clock. A transfer happens on the clock edge where
// valid and ready are both high. Hold valid and its payload until then.
//   cmd_valid/cmd_ready  one command
//   cmd_we               1 = write, 0 = read
//   cmd_addr             address of the first byte
//   cmd_len              number of beats minus 1
//   cmd_size, cmd_burst  same encoding as AxSIZE, AxBURST
//   wr_valid/wr_ready    write data, one item per beat. wr_data and wr_strb are
//                        already on the byte lanes AXI expects for that beat.
//   rd_valid/rd_ready    read data, one item per beat, on the AXI byte lanes.
//                        rd_err: this beat failed. rd_last: last beat of the
//                        command (not of each burst).
//   rsp_valid            exactly ONE cycle high when the command is finished
//   rsp_err              1 = at least one beat or burst returned SLVERR/DECERR
// After an error the rest of the command still runs, so the number of data
// items is always cmd_len + 1. EXOKAY cannot occur and is treated as OKAY.
//
// Relied on from the user logic:
//   - FIXED: at most 16 beats. WRAP: 2, 4, 8 or 16 beats, aligned start address.
//   - cmd_size is not wider than the bus
//   - write data does not wait for anything but wr_ready (section A3.3)
//
// Transaction flow:
//   IDLE  : cmd_ready high. The command is latched on its handshake.
//   CALC  : work out the length of the next burst.
//   WRITE : AWVALID high until AWREADY. At the same time one write data item per
//           cycle moves through the WDATA register. The two channels are
//           independent, so the slave may accept them in any order.
//   BRSP  : BREADY high until BVALID, then CALC if beats are left, else DONE.
//   READ  : ARVALID high until ARREADY. R beats go straight to the user. After
//           the last beat CALC if beats are left, else DONE.
//   DONE  : rsp_valid high for one cycle.
// -----------------------------------------------------------------------------
module axi4_master_bpi #(
    parameter int              DATA_W = 64,
    parameter int              ADDR_W = 32,
    parameter int              ID_W   = 4,
    parameter int              LEN_W  = 16,        // width of cmd_len, >= 8
    parameter logic [ID_W-1:0] AXI_ID = '0,
    parameter logic [2:0]      PROT   = 3'b000,    // [0] priv, [1] non-secure, [2] instruction
    parameter logic [3:0]      CACHE  = 4'b0000    // device, non-bufferable
) (
    input  logic                 ACLK,
    input  logic                 ARESETn,

    // ---- user: command
    input  logic                 cmd_valid,
    output logic                 cmd_ready,
    input  logic                 cmd_we,
    input  logic [ADDR_W-1:0]    cmd_addr,
    input  logic [LEN_W-1:0]     cmd_len,
    input  logic [2:0]           cmd_size,
    input  logic [1:0]           cmd_burst,

    // ---- user: write data
    input  logic                 wr_valid,
    output logic                 wr_ready,
    input  logic [DATA_W-1:0]    wr_data,
    input  logic [DATA_W/8-1:0]  wr_strb,

    // ---- user: read data
    output logic                 rd_valid,
    input  logic                 rd_ready,
    output logic [DATA_W-1:0]    rd_data,
    output logic                 rd_err,
    output logic                 rd_last,

    // ---- user: result
    output logic                 rsp_valid,
    output logic                 rsp_err,

    // ---- write address channel
    output logic                 AWVALID,
    input  logic                 AWREADY,
    output logic [ID_W-1:0]      AWID,
    output logic [ADDR_W-1:0]    AWADDR,
    output logic [7:0]           AWLEN,
    output logic [2:0]           AWSIZE,
    output logic [1:0]           AWBURST,
    output logic                 AWLOCK,
    output logic [3:0]           AWCACHE,
    output logic [2:0]           AWPROT,
    output logic [3:0]           AWQOS,
    output logic [3:0]           AWREGION,

    // ---- write data channel
    output logic                 WVALID,
    input  logic                 WREADY,
    output logic [DATA_W-1:0]    WDATA,
    output logic [DATA_W/8-1:0]  WSTRB,
    output logic                 WLAST,

    // ---- write response channel
    input  logic                 BVALID,
    output logic                 BREADY,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [ID_W-1:0]      BID,
    input  logic [1:0]           BRESP,
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- read address channel
    output logic                 ARVALID,
    input  logic                 ARREADY,
    output logic [ID_W-1:0]      ARID,
    output logic [ADDR_W-1:0]    ARADDR,
    output logic [7:0]           ARLEN,
    output logic [2:0]           ARSIZE,
    output logic [1:0]           ARBURST,
    output logic                 ARLOCK,
    output logic [3:0]           ARCACHE,
    output logic [2:0]           ARPROT,
    output logic [3:0]           ARQOS,
    output logic [3:0]           ARREGION,

    // ---- read data channel
    input  logic                 RVALID,
    output logic                 RREADY,
    input  logic [DATA_W-1:0]    RDATA,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [ID_W-1:0]      RID,
    input  logic [1:0]           RRESP,
    input  logic                 RLAST
    /* verilator lint_on UNUSEDSIGNAL */
);

    localparam int PAGE_W = 12;                     // a burst stays inside 4 KB

    localparam logic [1:0] BURST_INCR = 2'b01;

    if (LEN_W < 8) begin : gen_param_check
        $error("LEN_W must be at least 8");
    end

    typedef enum logic [2:0] {
        IDLE  = 3'b000,
        CALC  = 3'b001,
        WRITE = 3'b011,
        BRSP  = 3'b010,
        READ  = 3'b101,
        DONE  = 3'b100,
        XXX   = 'x
    } state_e;

    state_e state, next;

    // command in flight
    logic              is_write;
    logic [ADDR_W-1:0] addr;                        // start address of the burst
    logic [LEN_W-1:0]  left;                        // beats left in the command, minus 1
    logic [2:0]        size;
    logic [1:0]        burst;
    logic              err;

    // burst in flight
    logic [7:0]        len;                         // AxLEN
    logic [7:0]        beats;                       // beats still to do, minus 1
    logic              more;                        // another burst follows

    // data streams open: beats of this burst are still to be taken / returned
    logic wr_open, rd_open;

    logic cmd_hs, wr_hs, rd_hs, b_hs;
    logic aw_pend, w_pend, ar_pend;                 // still unaccepted AFTER the coming edge
    logic last, wr_done, rd_done;

    logic n_cmd_ready, n_rsp_valid, n_wr_open, n_rd_open;
    logic n_awvalid, n_wvalid, n_bready, n_arvalid;

    assign cmd_hs  = cmd_valid && cmd_ready;
    assign wr_hs   = wr_valid  && wr_ready;
    assign rd_hs   = RVALID    && RREADY;
    assign b_hs    = BVALID    && BREADY;

    assign aw_pend = AWVALID && !AWREADY;
    assign w_pend  = WVALID  && !WREADY;
    assign ar_pend = ARVALID && !ARREADY;

    assign last    = (beats == '0);
    assign wr_done = !wr_open && !w_pend && !aw_pend;
    assign rd_done = rd_hs && last;

    // ---- (1) state register ------------------------------------------------
    always_ff @(posedge ACLK or negedge ARESETn)
        if (!ARESETn) state <= IDLE;
        else          state <= next;

    // ---- (2) next-state logic ----------------------------------------------
    always_comb begin
        next = XXX;
        case (state)
            IDLE   : if (cmd_hs)                next = CALC;
                     else                       next = IDLE;   //@ loopback
            CALC   : if (is_write)              next = WRITE;
                     else                       next = READ;
            WRITE  : if (wr_done)               next = BRSP;
                     else                       next = WRITE;  //@ loopback
            BRSP   : if      (b_hs && more)     next = CALC;
                     else if (b_hs)             next = DONE;
                     else                       next = BRSP;   //@ loopback
            READ   : if      (rd_done && more)  next = CALC;
                     else if (rd_done)          next = DONE;
                     else                       next = READ;   //@ loopback
            DONE   :                            next = IDLE;
            default:                            next = XXX;
        endcase
    end

    // ---- (3) next-output logic (values the outputs take NEXT cycle) ----------
    always_comb begin
        n_cmd_ready = '0;
        n_rsp_valid = '0;
        n_wr_open   = '0;
        n_rd_open   = '0;
        n_awvalid   = '0;
        n_wvalid    = '0;
        n_bready    = '0;
        n_arvalid   = '0;
        case (state)
            IDLE   : n_cmd_ready = !cmd_hs;             // stay ready until accepted
            CALC   : begin
                         n_awvalid = is_write;
                         n_wr_open = is_write;
                         n_arvalid = !is_write;
                         n_rd_open = !is_write;
                     end
            WRITE  : begin
                         n_awvalid = aw_pend;           // each channel drops at its own handshake
                         n_wvalid  = wr_hs || w_pend;
                         n_wr_open = wr_open && !(wr_hs && last);
                         n_bready  = wr_done;
                     end
            BRSP   : begin
                         n_bready    = !b_hs;
                         n_rsp_valid = b_hs && !more;
                     end
            READ   : begin
                         n_arvalid   = ar_pend;
                         n_rd_open   = !rd_done;
                         n_rsp_valid = rd_done && !more;
                     end
            DONE   : n_cmd_ready = '1;
            default: begin
                n_cmd_ready = 'x;  n_rsp_valid = 'x;
                n_wr_open   = 'x;  n_rd_open   = 'x;
                n_awvalid   = 'x;  n_wvalid    = 'x;
                n_bready    = 'x;  n_arvalid   = 'x;
            end
        endcase
    end

    // ---- (4) output register -----------------------------------------------
    always_ff @(posedge ACLK or negedge ARESETn)
        if (!ARESETn) begin
            cmd_ready <= '0;  rsp_valid <= '0;
            wr_open   <= '0;  rd_open   <= '0;
            AWVALID   <= '0;  WVALID    <= '0;
            BREADY    <= '0;  ARVALID   <= '0;
        end else begin
            cmd_ready <= n_cmd_ready;  rsp_valid <= n_rsp_valid;
            wr_open   <= n_wr_open;    rd_open   <= n_rd_open;
            AWVALID   <= n_awvalid;    WVALID    <= n_wvalid;
            BREADY    <= n_bready;     ARVALID   <= n_arvalid;
        end

    // ---- datapath: length of the next burst (used in CALC) -------------------
    // Everything here is "minus 1", like AxLEN. ~addr is the distance to the
    // last byte of the 4 KB page, so no subtraction is needed. The result is
    // also right for an unaligned address.
    logic [PAGE_W-1:0] to_page_end;
    logic [7:0]        max_len, calc_len;
    logic              fits;

    assign to_page_end = ~addr[PAGE_W-1:0] >> size;
    assign max_len     = (to_page_end > PAGE_W'(255)) ? 8'd255 : to_page_end[7:0];
    // FIXED and WRAP never leave their page and are never split
    assign fits        = (burst != BURST_INCR) || (left <= LEN_W'(max_len));
    assign calc_len    = fits ? left[7:0] : max_len;

    // ---- datapath: start address of the following burst ----------------------
    // Only used when an INCR command is split. Clearing the bits below the beat
    // size aligns the address after an unaligned first burst.
    logic [ADDR_W-1:0] addr_nxt;

    assign addr_nxt = ((addr >> size) + ADDR_W'(len) + 1'b1) << size;

    // ---- datapath registers ---------------------------------------------------
    always_ff @(posedge ACLK) begin
        if (state == IDLE) begin
            is_write <= cmd_we;
            addr     <= cmd_addr;
            left     <= cmd_len;
            size     <= cmd_size;
            burst    <= cmd_burst;
            err      <= '0;
        end
        if (state == CALC) begin
            len   <= calc_len;
            beats <= calc_len;
            more  <= !fits;
        end
        if (wr_hs || rd_hs)
            beats <= beats - 1'b1;
        if (wr_hs) begin
            WDATA <= wr_data;
            WSTRB <= wr_strb;
            WLAST <= last;
        end
        if ((b_hs && BRESP[1]) || (rd_hs && RRESP[1]))
            err <= '1;
        if ((b_hs || rd_done) && more) begin
            addr <= addr_nxt;
            left <= left - LEN_W'(len) - 1'b1;
        end
    end

    // ---- user data streams ----------------------------------------------------
    assign wr_ready = wr_open && !w_pend;           // WDATA register is free or being emptied
    assign RREADY   = rd_open && rd_ready;
    assign rd_valid = rd_open && RVALID;
    assign rd_data  = RDATA;
    assign rd_err   = RRESP[1];
    assign rd_last  = last && !more;
    assign rsp_err  = err;

    // ---- AXI payloads: shared, only the matching VALID is ever high -----------
    assign AWADDR   = addr;       assign ARADDR   = addr;
    assign AWLEN    = len;        assign ARLEN    = len;
    assign AWSIZE   = size;       assign ARSIZE   = size;
    assign AWBURST  = burst;      assign ARBURST  = burst;
    assign AWID     = AXI_ID;     assign ARID     = AXI_ID;
    assign AWPROT   = PROT;       assign ARPROT   = PROT;
    assign AWCACHE  = CACHE;      assign ARCACHE  = CACHE;
    assign AWLOCK   = '0;         assign ARLOCK   = '0;
    assign AWQOS    = '0;         assign ARQOS    = '0;
    assign AWREGION = '0;         assign ARREGION = '0;

endmodule
