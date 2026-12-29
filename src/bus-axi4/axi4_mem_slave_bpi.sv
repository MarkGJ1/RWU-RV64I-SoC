`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// axi4_mem_slave_bpi.sv : full AXI4 slave BPI for an on-chip memory (I-mem)
//
// Sits between a full AXI4 link and a synchronous single-port memory. On the
// I-mem side QSPI drives AW/W/B (program load) and the fetch stage drives AR/R.
//
//  * One outstanding transaction. Reads and writes share one FSM, one address
//    counter and one beat counter to save area. If both are waiting in IDLE,
//    the write goes first.
//  * Four states, Cummings/Chambers "4-always-block" style:
//      (1) state register   (2) next-state logic (always_comb)
//      (3) next-output logic (always_comb)   (4) output register
//    plus one datapath block (address, beat counter, ID, error flag).
//  * No combinatorial path from an AXI input to an AXI output. READY, VALID and
//    RLAST are registered; RDATA is the memory's own output register.
//  * Asynchronous, active-low reset (ARESETn). Only the FSM and the handshake
//    outputs are reset. Payload registers are don't care while VALID is low.
//
// AXI4 coverage (IHI0022H)
//   Bursts     INCR 1..256 beats, WRAP 2/4/8/16, FIXED 1..16
//   Sizes      1 byte up to the full bus width (narrow transfers), unaligned
//              start address. Reads always return the whole memory word.
//   IDs        returned unchanged on BID / RID
//   Responses  OKAY, or SLVERR for a burst outside [BASE_ADDR, +2**MEM_ADDR_W).
//              Such a burst runs to its full length and writes nothing.
//   AxLOCK     ignored: an exclusive access gets OKAY, never EXOKAY, and an
//              exclusive write updates the memory (allowed, section A7.2)
//   AxCACHE, AxPROT, AxQOS, AxREGION   accepted, no effect
//   WLAST      not used: the length comes from AWLEN, as AXI4 requires both to agree
// Relied on from the master (AXI4 rules): no burst crosses a 4 KB boundary,
// AxSIZE is not wider than the bus, WRAP start addresses are aligned.
//
// Memory interface, single clock:
//   mem_en            access in this cycle; mem_we = 1 write, 0 read
//   mem_addr          word address
//   mem_wdata/wstrb   write data and byte enables
//   mem_rdata         valid one cycle after a read, and must HOLD its value
//                     until the next read (a block RAM without extra output
//                     register does this when its enable is low)
//
// Transaction flow:
//   IDLE  : wait for AWVALID or ARVALID and latch that channel's payload.
//   WRITE : AWREADY high in the first cycle only. WREADY high: one beat is
//           written per cycle with WVALID.
//   BRSP  : BVALID high until BREADY.
//   READ  : ARREADY high in the first cycle only, while the first word is read.
//           Then RVALID high, one beat per cycle while RREADY is high.
// Latching in IDLE is safe because AXI keeps a payload stable while VALID waits
// for READY. An N-beat read takes N + 2 cycles from ARVALID to the last beat,
// an N-beat write N + 2 cycles including the response (no stalls).
// -----------------------------------------------------------------------------
module axi4_mem_slave_bpi #(
    parameter int                DATA_W     = 64,
    parameter int                ADDR_W     = 32,
    parameter int                ID_W       = 4,
    parameter int                MEM_ADDR_W = 16,   // log2(memory size in bytes), >= 12
    parameter logic [ADDR_W-1:0] BASE_ADDR  = '0    // aligned to the memory size
) (
    input  logic                 ACLK,
    input  logic                 ARESETn,

    // ---- write address channel
    input  logic                 AWVALID,
    output logic                 AWREADY,
    input  logic [ID_W-1:0]      AWID,
    input  logic [ADDR_W-1:0]    AWADDR,
    input  logic [7:0]           AWLEN,
    input  logic [2:0]           AWSIZE,
    input  logic [1:0]           AWBURST,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic                 AWLOCK,
    input  logic [3:0]           AWCACHE,
    input  logic [2:0]           AWPROT,
    input  logic [3:0]           AWQOS,
    input  logic [3:0]           AWREGION,
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- write data channel
    input  logic                 WVALID,
    output logic                 WREADY,
    input  logic [DATA_W-1:0]    WDATA,
    input  logic [DATA_W/8-1:0]  WSTRB,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic                 WLAST,
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- write response channel
    output logic                 BVALID,
    input  logic                 BREADY,
    output logic [ID_W-1:0]      BID,
    output logic [1:0]           BRESP,

    // ---- read address channel
    input  logic                 ARVALID,
    output logic                 ARREADY,
    input  logic [ID_W-1:0]      ARID,
    input  logic [ADDR_W-1:0]    ARADDR,
    input  logic [7:0]           ARLEN,
    input  logic [2:0]           ARSIZE,
    input  logic [1:0]           ARBURST,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic                 ARLOCK,
    input  logic [3:0]           ARCACHE,
    input  logic [2:0]           ARPROT,
    input  logic [3:0]           ARQOS,
    input  logic [3:0]           ARREGION,
    /* verilator lint_on UNUSEDSIGNAL */

    // ---- read data channel
    output logic                 RVALID,
    input  logic                 RREADY,
    output logic [ID_W-1:0]      RID,
    output logic [DATA_W-1:0]    RDATA,
    output logic [1:0]           RRESP,
    output logic                 RLAST,

    // ---- memory interface
    output logic                                    mem_en,
    output logic                                    mem_we,
    output logic [MEM_ADDR_W-$clog2(DATA_W/8)-1:0]  mem_addr,
    output logic [DATA_W-1:0]                       mem_wdata,
    output logic [DATA_W/8-1:0]                     mem_wstrb,
    input  logic [DATA_W-1:0]                       mem_rdata
);

    localparam int PAGE_W = 12;                     // a burst stays inside 4 KB
    localparam int LANE_W = $clog2(DATA_W/8);

    localparam logic [1:0] RESP_OKAY   = 2'b00;
    localparam logic [1:0] RESP_SLVERR = 2'b10;
    localparam logic [1:0] BURST_FIXED = 2'b00;
    localparam logic [1:0] BURST_WRAP  = 2'b10;

    if (MEM_ADDR_W < PAGE_W) begin : gen_param_check
        $error("MEM_ADDR_W must be at least 12 (4 KB)");
    end

    typedef enum logic [1:0] {
        IDLE  = 2'b00,
        WRITE = 2'b01,
        BRSP  = 2'b11,
        READ  = 2'b10,
        XXX   = 'x
    } state_e;

    state_e state, next;

    // transaction in flight
    logic [MEM_ADDR_W-1:0] addr;                    // byte address of the next beat
    logic [PAGE_W-1:0]     mask;                    // address bits that may change
    logic [2:0]            size;
    logic [7:0]            beats;                   // beats still to do, minus 1
    logic [ID_W-1:0]       id;
    logic                  err;

    logic last, wr_beat, rd_beat, rd_done;
    logic n_awready, n_wready, n_arready, n_bvalid, n_rvalid, n_rlast;

    assign last    = (beats == '0);
    assign wr_beat = (state == WRITE) && WVALID;    // WREADY is high in WRITE
    assign rd_done = RVALID && RREADY && RLAST;
    // read the next word when the R channel is empty or is being emptied
    assign rd_beat = (state == READ) && (!RVALID || (RREADY && !RLAST));

    // ---- (1) state register ------------------------------------------------
    always_ff @(posedge ACLK or negedge ARESETn)
        if (!ARESETn) state <= IDLE;
        else          state <= next;

    // ---- (2) next-state logic ----------------------------------------------
    always_comb begin
        next = XXX;
        case (state)
            IDLE   : if      (AWVALID)          next = WRITE;
                     else if (ARVALID)          next = READ;
                     else                       next = IDLE;   //@ loopback
            WRITE  : if (WVALID && last)        next = BRSP;
                     else                       next = WRITE;  //@ loopback
            BRSP   : if (BREADY)                next = IDLE;
                     else                       next = BRSP;   //@ loopback
            READ   : if (rd_done)               next = IDLE;
                     else                       next = READ;   //@ loopback
            default:                            next = XXX;
        endcase
    end

    // ---- (3) next-output logic (values the outputs take NEXT cycle) ----------
    always_comb begin
        n_awready = '0;
        n_wready  = '0;
        n_bvalid  = '0;
        n_arready = '0;
        n_rvalid  = '0;
        n_rlast   = '0;
        case (state)
            IDLE   : if (AWVALID) begin
                         n_awready = '1;
                         n_wready  = '1;
                     end else if (ARVALID)
                         n_arready = '1;
            WRITE  : if (WVALID && last) n_bvalid = '1;
                     else                n_wready = '1;
            BRSP   : n_bvalid = !BREADY;                // hold until accepted
            READ   : if (!rd_done) begin
                         n_rvalid = '1;
                         n_rlast  = rd_beat ? last : RLAST;
                     end
            default: begin
                n_awready = 'x;  n_wready = 'x;  n_bvalid = 'x;
                n_arready = 'x;  n_rvalid = 'x;  n_rlast  = 'x;
            end
        endcase
    end

    // ---- (4) output register -----------------------------------------------
    always_ff @(posedge ACLK or negedge ARESETn)
        if (!ARESETn) begin
            AWREADY <= '0;  WREADY <= '0;  BVALID <= '0;
            ARREADY <= '0;  RVALID <= '0;  RLAST  <= '0;
        end else begin
            AWREADY <= n_awready;  WREADY <= n_wready;  BVALID <= n_bvalid;
            ARREADY <= n_arready;  RVALID <= n_rvalid;  RLAST  <= n_rlast;
        end

    // ---- datapath: selected address channel ----------------------------------
    logic [ADDR_W-1:0] req_addr;
    logic [7:0]        req_len;
    logic [2:0]        req_size;
    logic [1:0]        req_burst;
    logic [PAGE_W-1:0] req_mask;

    assign req_addr  = AWVALID ? AWADDR  : ARADDR;
    assign req_len   = AWVALID ? AWLEN   : ARLEN;
    assign req_size  = AWVALID ? AWSIZE  : ARSIZE;
    assign req_burst = AWVALID ? AWBURST : ARBURST;

    // The burst type becomes a mask of the address bits that may change:
    // FIXED none, INCR all, WRAP only the offset inside the wrap block.
    always_comb
        case (req_burst)
            BURST_FIXED: req_mask = '0;
            BURST_WRAP : req_mask = ((PAGE_W'(req_len) + 1'b1) << req_size) - 1'b1;
            default    : req_mask = '1;
        endcase

    // ---- datapath: address of the following beat -----------------------------
    // The spec aligns the address after an unaligned first beat. That is not
    // needed here: both addresses always fall into the same memory word, and
    // the byte lanes come from WSTRB (writes) or the master (reads).
    logic [PAGE_W-1:0] incr, addr_nxt;

    assign incr     = addr[PAGE_W-1:0] + (PAGE_W'(1) << size);  // + bytes per beat
    assign addr_nxt = (addr[PAGE_W-1:0] & ~mask) | (incr & mask);

    // ---- datapath registers ---------------------------------------------------
    always_ff @(posedge ACLK)
        if (state == IDLE) begin
            addr  <= req_addr[MEM_ADDR_W-1:0];
            mask  <= req_mask;
            size  <= req_size;
            beats <= req_len;
            id    <= AWVALID ? AWID : ARID;
            err   <= ((req_addr ^ BASE_ADDR) >> MEM_ADDR_W) != '0;
        end else if (wr_beat || rd_beat) begin
            addr[PAGE_W-1:0] <= addr_nxt;
            beats            <= beats - 1'b1;
        end

    // ---- memory interface ---------------------------------------------------
    assign mem_en    = (wr_beat || rd_beat) && !err;
    assign mem_we    = wr_beat;
    assign mem_addr  = addr[MEM_ADDR_W-1:LANE_W];
    assign mem_wdata = WDATA;
    assign mem_wstrb = WSTRB;

    // ---- response payloads --------------------------------------------------
    assign BID   = id;
    assign RID   = id;
    assign BRESP = err ? RESP_SLVERR : RESP_OKAY;
    assign RRESP = err ? RESP_SLVERR : RESP_OKAY;
    assign RDATA = mem_rdata;

endmodule
