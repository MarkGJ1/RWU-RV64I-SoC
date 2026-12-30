`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// bus_top.sv : bus subsystem top level
//
// Contains every master and slave BPI and the AXI4-Lite crossbar. The core, both
// memories, the QSPI controller and the peripherals are outside.
//
//   fetch stage ----- AXI4 master (read) ---\
//        |                                   >-- AXI4 slave -- imem_* (I-mem)
//        |     QSPI - AXI4 master (write) --/
//        |
//        +----------- AXI-Lite master --\
//                                        >-- crossbar -- AXI-Lite slave x N_PERIPH
//        +----------- AXI-Lite master --/                -- periph_* (QSPI and peripherals)
//        |
//   load/store ------ AXI4 master ---------- AXI4 slave -- dmem_* (D-mem)
//   stage
//
//  * Only wiring: no registers and no FSM of its own. Behaviour and timing of each
//    port are described in the header of the BPI behind it.
//  * Fetch and load/store each have two command ports, one for their memory (_mem)
//    and one for the peripheral bus (_lite). The stage picks the port by address;
//    this module does not check that the choice fits the map.
//  * I-mem has no arbiter: fetch uses only the read channels, the QSPI only the
//    write channels. The I-mem slave runs one burst at a time, so a slow QSPI
//    burst holds up fetches from I-mem until it is finished. AXI gives no order
//    between the two: software must wait until the copy is done before it jumps.
//  * All memory bursts are INCR with 8-byte beats. Smaller stores use wr_strb.
//  * An address outside a memory returns an error from that memory's slave BPI
//    (SLVERR). An address no crossbar window claims returns DECERR.
//  * Single clock, asynchronous active-low reset.
//
// Address map: PLACEHOLDERS until the top-level team provides the real one.
//   I-mem  0x0000_0000, 64 KB          D-mem  0x2000_0000, 64 KB
//   peripheral 0  0x4000_0000, 4 KB    planned for the QSPI registers
//   peripheral 1  0x4000_1000, 4 KB
//   peripheral 2  0x4000_2000, 4 KB
// N_PERIPH sets the number of peripherals. Set SLAVE_BASE and SLAVE_MASK with it:
// one 32-bit entry per peripheral, peripheral 0 in the lowest bits. Overlapping
// windows stop the elaboration. A peripheral gets the offset inside its window, not
// the full address. For fetches straight from flash (XIP) the QSPI window has to grow
// to the size of the flash.
//
// The QSPI is connected like every other peripheral, through our slave BPI and its
// native register port. The current qspi_top has its own 32-bit AXI4-Lite slave
// instead, so it does not plug in directly yet.
//
// Every periph_* port is an array with one entry per peripheral.
// -----------------------------------------------------------------------------
module bus_top #(
    parameter  int N_PERIPH    = 3,                 // >= 1
    parameter  int IMEM_ADDR_W = 16,                // log2(size in bytes), >= 12
    parameter  int DMEM_ADDR_W = 16,
    parameter  logic [31:0] IMEM_BASE = 32'h0000_0000,
    parameter  logic [31:0] DMEM_BASE = 32'h2000_0000,
    parameter  logic [N_PERIPH*32-1:0] SLAVE_BASE = {32'h4000_2000, 32'h4000_1000, 32'h4000_0000},
    parameter  logic [N_PERIPH*32-1:0] SLAVE_MASK = {N_PERIPH{32'hFFFF_F000}},
    localparam int ADDR_W      = 32,
    localparam int DATA_W      = 64,
    localparam int STRB_W      = DATA_W/8
) (
    input  logic                     ACLK,
    input  logic                     ARESETn,

    // ---- fetch stage: I-mem (axi4_master_bpi, read only)
    input  logic                     fetch_mem_cmd_valid,
    output logic                     fetch_mem_cmd_ready,
    input  logic [ADDR_W-1:0]        fetch_mem_cmd_addr,
    input  logic [7:0]               fetch_mem_cmd_len,     // beats minus 1
    output logic                     fetch_mem_rd_valid,
    input  logic                     fetch_mem_rd_ready,
    output logic [DATA_W-1:0]        fetch_mem_rd_data,
    output logic                     fetch_mem_rd_err,
    output logic                     fetch_mem_rd_last,
    output logic                     fetch_mem_rsp_valid,
    output logic                     fetch_mem_rsp_err,

    // ---- fetch stage: peripheral bus (axil_master_bpi, read only)
    input  logic                     fetch_lite_cmd_valid,
    output logic                     fetch_lite_cmd_ready,
    input  logic [ADDR_W-1:0]        fetch_lite_cmd_addr,
    output logic                     fetch_lite_rsp_valid,
    output logic [DATA_W-1:0]        fetch_lite_rsp_rdata,
    output logic                     fetch_lite_rsp_err,

    // ---- load/store stage: D-mem (axi4_master_bpi)
    input  logic                     ls_mem_cmd_valid,
    output logic                     ls_mem_cmd_ready,
    input  logic                     ls_mem_cmd_we,
    input  logic [ADDR_W-1:0]        ls_mem_cmd_addr,
    input  logic [7:0]               ls_mem_cmd_len,        // beats minus 1
    input  logic                     ls_mem_wr_valid,
    output logic                     ls_mem_wr_ready,
    input  logic [DATA_W-1:0]        ls_mem_wr_data,
    input  logic [STRB_W-1:0]        ls_mem_wr_strb,
    output logic                     ls_mem_rd_valid,
    input  logic                     ls_mem_rd_ready,
    output logic [DATA_W-1:0]        ls_mem_rd_data,
    output logic                     ls_mem_rd_err,
    output logic                     ls_mem_rd_last,
    output logic                     ls_mem_rsp_valid,
    output logic                     ls_mem_rsp_err,

    // ---- load/store stage: peripheral bus (axil_master_bpi)
    input  logic                     ls_lite_cmd_valid,
    output logic                     ls_lite_cmd_ready,
    input  logic                     ls_lite_cmd_we,
    input  logic [ADDR_W-1:0]        ls_lite_cmd_addr,
    input  logic [DATA_W-1:0]        ls_lite_cmd_wdata,
    input  logic [STRB_W-1:0]        ls_lite_cmd_wstrb,
    output logic                     ls_lite_rsp_valid,
    output logic [DATA_W-1:0]        ls_lite_rsp_rdata,
    output logic                     ls_lite_rsp_err,

    // ---- QSPI: program copy into I-mem (axi4_master_bpi, write only)
    input  logic                     qspi_mem_cmd_valid,
    output logic                     qspi_mem_cmd_ready,
    input  logic [ADDR_W-1:0]        qspi_mem_cmd_addr,
    input  logic [15:0]              qspi_mem_cmd_len,      // beats minus 1
    input  logic                     qspi_mem_wr_valid,
    output logic                     qspi_mem_wr_ready,
    input  logic [DATA_W-1:0]        qspi_mem_wr_data,
    input  logic [STRB_W-1:0]        qspi_mem_wr_strb,
    output logic                     qspi_mem_rsp_valid,
    output logic                     qspi_mem_rsp_err,

    // ---- peripherals: native register interface (axil_slave_bpi)
    output logic [N_PERIPH-1:0][ADDR_W-1:0] periph_addr,    // offset inside the window
    output logic [N_PERIPH-1:0][DATA_W-1:0] periph_wdata,
    output logic [N_PERIPH-1:0][STRB_W-1:0] periph_wstrb,
    output logic [N_PERIPH-1:0]             periph_we,
    output logic [N_PERIPH-1:0]             periph_re,
    input  logic [N_PERIPH-1:0][DATA_W-1:0] periph_rdata,
    input  logic [N_PERIPH-1:0]             periph_err,

    // ---- I-mem and D-mem: synchronous memory ports (axi4_mem_slave_bpi)
    output logic                     imem_en,
    output logic                     imem_we,
    output logic [IMEM_ADDR_W-4:0]   imem_addr,             // 64-bit word address
    output logic [DATA_W-1:0]        imem_wdata,
    output logic [STRB_W-1:0]        imem_wstrb,
    input  logic [DATA_W-1:0]        imem_rdata,
    output logic                     dmem_en,
    output logic                     dmem_we,
    output logic [DMEM_ADDR_W-4:0]   dmem_addr,
    output logic [DATA_W-1:0]        dmem_wdata,
    output logic [STRB_W-1:0]        dmem_wstrb,
    input  logic [DATA_W-1:0]        dmem_rdata
);

    localparam int ID_W = 4;

    localparam logic [2:0] SIZE_8B    = 3'b011;
    localparam logic [1:0] BURST_INCR = 2'b01;
    localparam logic [2:0] PROT_DATA  = 3'b000;     // AxPROT[2] = instruction access
    localparam logic [2:0] PROT_INSTR = 3'b100;

    // ---- address map check: no two windows may overlap ------------------------
    localparam logic [31:0] IMEM_MASK = 32'hFFFF_FFFF << IMEM_ADDR_W;
    localparam logic [31:0] DMEM_MASK = 32'hFFFF_FFFF << DMEM_ADDR_W;
    localparam logic [(N_PERIPH+2)*32-1:0] ALL_BASE = {DMEM_BASE, IMEM_BASE, SLAVE_BASE};
    localparam logic [(N_PERIPH+2)*32-1:0] ALL_MASK = {DMEM_MASK, IMEM_MASK, SLAVE_MASK};

    for (genvar i = 0; i < N_PERIPH+2; i++) begin : gen_map_i
        for (genvar j = i+1; j < N_PERIPH+2; j++) begin : gen_map_j
            if (((ALL_BASE[32*i +: 32] ^ ALL_BASE[32*j +: 32])
                 & ALL_MASK[32*i +: 32] & ALL_MASK[32*j +: 32]) == '0) begin : gen_overlap
                $error("bus_top: address windows %0d and %0d overlap (last two: I-mem, D-mem)", i, j);
            end
        end
    end

    // =========================================================================
    // I-mem link: the fetch stage reads, the QSPI writes. One AXI4 bus, each
    // master owns its own channels, so there is nothing to arbitrate.
    // =========================================================================
    logic                im_AWVALID, im_AWREADY, im_WVALID, im_WREADY, im_WLAST, im_BVALID, im_BREADY;
    logic                im_ARVALID, im_ARREADY, im_RVALID, im_RREADY, im_RLAST, im_AWLOCK, im_ARLOCK;
    logic [ID_W-1:0]     im_AWID, im_BID, im_ARID, im_RID;
    logic [ADDR_W-1:0]   im_AWADDR, im_ARADDR;
    logic [7:0]          im_AWLEN, im_ARLEN, im_WSTRB;
    logic [2:0]          im_AWSIZE, im_ARSIZE, im_AWPROT, im_ARPROT;
    logic [1:0]          im_AWBURST, im_ARBURST, im_BRESP, im_RRESP;
    logic [3:0]          im_AWCACHE, im_ARCACHE, im_AWQOS, im_ARQOS, im_AWREGION, im_ARREGION;
    logic [DATA_W-1:0]   im_WDATA, im_RDATA;

    axi4_master_bpi #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .LEN_W(8), .AXI_ID(ID_W'(0)), .PROT(PROT_INSTR)
    ) u_fetch_mem_master (
        .ACLK, .ARESETn,
        .cmd_valid(fetch_mem_cmd_valid), .cmd_ready(fetch_mem_cmd_ready), .cmd_we(1'b0),
        .cmd_addr(fetch_mem_cmd_addr), .cmd_len(fetch_mem_cmd_len), .cmd_size(SIZE_8B), .cmd_burst(BURST_INCR),
        .wr_valid(1'b0), .wr_ready(), .wr_data('0), .wr_strb('0),
        .rd_valid(fetch_mem_rd_valid), .rd_ready(fetch_mem_rd_ready), .rd_data(fetch_mem_rd_data),
        .rd_err(fetch_mem_rd_err), .rd_last(fetch_mem_rd_last),
        .rsp_valid(fetch_mem_rsp_valid), .rsp_err(fetch_mem_rsp_err),
        // write channels: not used
        .AWVALID(), .AWREADY(1'b0), .AWID(), .AWADDR(), .AWLEN(), .AWSIZE(), .AWBURST(), .AWLOCK(), .AWCACHE(),
        .AWPROT(), .AWQOS(), .AWREGION(), .WVALID(), .WREADY(1'b0), .WDATA(), .WSTRB(), .WLAST(),
        .BVALID(1'b0), .BREADY(), .BID('0), .BRESP('0),
        .ARVALID(im_ARVALID), .ARREADY(im_ARREADY), .ARID(im_ARID), .ARADDR(im_ARADDR), .ARLEN(im_ARLEN),
        .ARSIZE(im_ARSIZE), .ARBURST(im_ARBURST), .ARLOCK(im_ARLOCK), .ARCACHE(im_ARCACHE), .ARPROT(im_ARPROT),
        .ARQOS(im_ARQOS), .ARREGION(im_ARREGION),
        .RVALID(im_RVALID), .RREADY(im_RREADY), .RID(im_RID), .RDATA(im_RDATA), .RRESP(im_RRESP), .RLAST(im_RLAST)
    );

    axi4_master_bpi #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .LEN_W(16), .AXI_ID(ID_W'(1)), .PROT(PROT_DATA)
    ) u_qspi_mem_master (
        .ACLK, .ARESETn,
        .cmd_valid(qspi_mem_cmd_valid), .cmd_ready(qspi_mem_cmd_ready), .cmd_we(1'b1),
        .cmd_addr(qspi_mem_cmd_addr), .cmd_len(qspi_mem_cmd_len), .cmd_size(SIZE_8B), .cmd_burst(BURST_INCR),
        .wr_valid(qspi_mem_wr_valid), .wr_ready(qspi_mem_wr_ready), .wr_data(qspi_mem_wr_data), .wr_strb(qspi_mem_wr_strb),
        .rd_valid(), .rd_ready(1'b0), .rd_data(), .rd_err(), .rd_last(),
        .rsp_valid(qspi_mem_rsp_valid), .rsp_err(qspi_mem_rsp_err),
        .AWVALID(im_AWVALID), .AWREADY(im_AWREADY), .AWID(im_AWID), .AWADDR(im_AWADDR), .AWLEN(im_AWLEN),
        .AWSIZE(im_AWSIZE), .AWBURST(im_AWBURST), .AWLOCK(im_AWLOCK), .AWCACHE(im_AWCACHE), .AWPROT(im_AWPROT),
        .AWQOS(im_AWQOS), .AWREGION(im_AWREGION),
        .WVALID(im_WVALID), .WREADY(im_WREADY), .WDATA(im_WDATA), .WSTRB(im_WSTRB), .WLAST(im_WLAST),
        .BVALID(im_BVALID), .BREADY(im_BREADY), .BID(im_BID), .BRESP(im_BRESP),
        // read channels: not used
        .ARVALID(), .ARREADY(1'b0), .ARID(), .ARADDR(), .ARLEN(), .ARSIZE(), .ARBURST(), .ARLOCK(), .ARCACHE(),
        .ARPROT(), .ARQOS(), .ARREGION(), .RVALID(1'b0), .RREADY(), .RID('0), .RDATA('0), .RRESP('0), .RLAST(1'b0)
    );

    axi4_mem_slave_bpi #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .MEM_ADDR_W(IMEM_ADDR_W), .BASE_ADDR(IMEM_BASE)
    ) u_imem_slave (
        .ACLK, .ARESETn,
        .AWVALID(im_AWVALID), .AWREADY(im_AWREADY), .AWID(im_AWID), .AWADDR(im_AWADDR), .AWLEN(im_AWLEN),
        .AWSIZE(im_AWSIZE), .AWBURST(im_AWBURST), .AWLOCK(im_AWLOCK), .AWCACHE(im_AWCACHE), .AWPROT(im_AWPROT),
        .AWQOS(im_AWQOS), .AWREGION(im_AWREGION),
        .WVALID(im_WVALID), .WREADY(im_WREADY), .WDATA(im_WDATA), .WSTRB(im_WSTRB), .WLAST(im_WLAST),
        .BVALID(im_BVALID), .BREADY(im_BREADY), .BID(im_BID), .BRESP(im_BRESP),
        .ARVALID(im_ARVALID), .ARREADY(im_ARREADY), .ARID(im_ARID), .ARADDR(im_ARADDR), .ARLEN(im_ARLEN),
        .ARSIZE(im_ARSIZE), .ARBURST(im_ARBURST), .ARLOCK(im_ARLOCK), .ARCACHE(im_ARCACHE), .ARPROT(im_ARPROT),
        .ARQOS(im_ARQOS), .ARREGION(im_ARREGION),
        .RVALID(im_RVALID), .RREADY(im_RREADY), .RID(im_RID), .RDATA(im_RDATA), .RRESP(im_RRESP), .RLAST(im_RLAST),
        .mem_en(imem_en), .mem_we(imem_we), .mem_addr(imem_addr), .mem_wdata(imem_wdata), .mem_wstrb(imem_wstrb),
        .mem_rdata(imem_rdata)
    );

    // =========================================================================
    // D-mem link: load/store stage only
    // =========================================================================
    logic                dm_AWVALID, dm_AWREADY, dm_WVALID, dm_WREADY, dm_WLAST, dm_BVALID, dm_BREADY;
    logic                dm_ARVALID, dm_ARREADY, dm_RVALID, dm_RREADY, dm_RLAST, dm_AWLOCK, dm_ARLOCK;
    logic [ID_W-1:0]     dm_AWID, dm_BID, dm_ARID, dm_RID;
    logic [ADDR_W-1:0]   dm_AWADDR, dm_ARADDR;
    logic [7:0]          dm_AWLEN, dm_ARLEN, dm_WSTRB;
    logic [2:0]          dm_AWSIZE, dm_ARSIZE, dm_AWPROT, dm_ARPROT;
    logic [1:0]          dm_AWBURST, dm_ARBURST, dm_BRESP, dm_RRESP;
    logic [3:0]          dm_AWCACHE, dm_ARCACHE, dm_AWQOS, dm_ARQOS, dm_AWREGION, dm_ARREGION;
    logic [DATA_W-1:0]   dm_WDATA, dm_RDATA;

    axi4_master_bpi #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .LEN_W(8), .AXI_ID(ID_W'(0)), .PROT(PROT_DATA)
    ) u_ls_mem_master (
        .ACLK, .ARESETn,
        .cmd_valid(ls_mem_cmd_valid), .cmd_ready(ls_mem_cmd_ready), .cmd_we(ls_mem_cmd_we),
        .cmd_addr(ls_mem_cmd_addr), .cmd_len(ls_mem_cmd_len), .cmd_size(SIZE_8B), .cmd_burst(BURST_INCR),
        .wr_valid(ls_mem_wr_valid), .wr_ready(ls_mem_wr_ready), .wr_data(ls_mem_wr_data), .wr_strb(ls_mem_wr_strb),
        .rd_valid(ls_mem_rd_valid), .rd_ready(ls_mem_rd_ready), .rd_data(ls_mem_rd_data),
        .rd_err(ls_mem_rd_err), .rd_last(ls_mem_rd_last),
        .rsp_valid(ls_mem_rsp_valid), .rsp_err(ls_mem_rsp_err),
        .AWVALID(dm_AWVALID), .AWREADY(dm_AWREADY), .AWID(dm_AWID), .AWADDR(dm_AWADDR), .AWLEN(dm_AWLEN),
        .AWSIZE(dm_AWSIZE), .AWBURST(dm_AWBURST), .AWLOCK(dm_AWLOCK), .AWCACHE(dm_AWCACHE), .AWPROT(dm_AWPROT),
        .AWQOS(dm_AWQOS), .AWREGION(dm_AWREGION),
        .WVALID(dm_WVALID), .WREADY(dm_WREADY), .WDATA(dm_WDATA), .WSTRB(dm_WSTRB), .WLAST(dm_WLAST),
        .BVALID(dm_BVALID), .BREADY(dm_BREADY), .BID(dm_BID), .BRESP(dm_BRESP),
        .ARVALID(dm_ARVALID), .ARREADY(dm_ARREADY), .ARID(dm_ARID), .ARADDR(dm_ARADDR), .ARLEN(dm_ARLEN),
        .ARSIZE(dm_ARSIZE), .ARBURST(dm_ARBURST), .ARLOCK(dm_ARLOCK), .ARCACHE(dm_ARCACHE), .ARPROT(dm_ARPROT),
        .ARQOS(dm_ARQOS), .ARREGION(dm_ARREGION),
        .RVALID(dm_RVALID), .RREADY(dm_RREADY), .RID(dm_RID), .RDATA(dm_RDATA), .RRESP(dm_RRESP), .RLAST(dm_RLAST)
    );

    axi4_mem_slave_bpi #(
        .DATA_W(DATA_W), .ADDR_W(ADDR_W), .ID_W(ID_W), .MEM_ADDR_W(DMEM_ADDR_W), .BASE_ADDR(DMEM_BASE)
    ) u_dmem_slave (
        .ACLK, .ARESETn,
        .AWVALID(dm_AWVALID), .AWREADY(dm_AWREADY), .AWID(dm_AWID), .AWADDR(dm_AWADDR), .AWLEN(dm_AWLEN),
        .AWSIZE(dm_AWSIZE), .AWBURST(dm_AWBURST), .AWLOCK(dm_AWLOCK), .AWCACHE(dm_AWCACHE), .AWPROT(dm_AWPROT),
        .AWQOS(dm_AWQOS), .AWREGION(dm_AWREGION),
        .WVALID(dm_WVALID), .WREADY(dm_WREADY), .WDATA(dm_WDATA), .WSTRB(dm_WSTRB), .WLAST(dm_WLAST),
        .BVALID(dm_BVALID), .BREADY(dm_BREADY), .BID(dm_BID), .BRESP(dm_BRESP),
        .ARVALID(dm_ARVALID), .ARREADY(dm_ARREADY), .ARID(dm_ARID), .ARADDR(dm_ARADDR), .ARLEN(dm_ARLEN),
        .ARSIZE(dm_ARSIZE), .ARBURST(dm_ARBURST), .ARLOCK(dm_ARLOCK), .ARCACHE(dm_ARCACHE), .ARPROT(dm_ARPROT),
        .ARQOS(dm_ARQOS), .ARREGION(dm_ARREGION),
        .RVALID(dm_RVALID), .RREADY(dm_RREADY), .RID(dm_RID), .RDATA(dm_RDATA), .RRESP(dm_RRESP), .RLAST(dm_RLAST),
        .mem_en(dmem_en), .mem_we(dmem_we), .mem_addr(dmem_addr), .mem_wdata(dmem_wdata), .mem_wstrb(dmem_wstrb),
        .mem_rdata(dmem_rdata)
    );

    // =========================================================================
    // Peripheral bus: two AXI4-Lite masters, crossbar, N_PERIPH slaves
    // xs_ = crossbar slave ports, [0] fetch, [1] load/store
    // xm_ = crossbar master ports, [p] peripheral p
    // =========================================================================
    localparam int N_M   = 2;
    localparam int FETCH = 0;
    localparam int LS    = 1;

    logic [N_M-1:0]             xs_AWVALID, xs_AWREADY, xs_WVALID, xs_WREADY, xs_BVALID, xs_BREADY;
    logic [N_M-1:0]             xs_ARVALID, xs_ARREADY, xs_RVALID, xs_RREADY;
    logic [N_M-1:0][ADDR_W-1:0] xs_AWADDR, xs_ARADDR;
    logic [N_M-1:0][2:0]        xs_AWPROT, xs_ARPROT;
    logic [N_M-1:0][DATA_W-1:0] xs_WDATA, xs_RDATA;
    logic [N_M-1:0][STRB_W-1:0] xs_WSTRB;
    logic [N_M-1:0][1:0]        xs_BRESP, xs_RRESP;

    logic [N_PERIPH-1:0]             xm_AWVALID, xm_AWREADY, xm_WVALID, xm_WREADY, xm_BVALID, xm_BREADY;
    logic [N_PERIPH-1:0]             xm_ARVALID, xm_ARREADY, xm_RVALID, xm_RREADY;
    logic [N_PERIPH-1:0][ADDR_W-1:0] xm_AWADDR, xm_ARADDR;
    logic [N_PERIPH-1:0][2:0]        xm_AWPROT, xm_ARPROT;
    logic [N_PERIPH-1:0][DATA_W-1:0] xm_WDATA, xm_RDATA;
    logic [N_PERIPH-1:0][STRB_W-1:0] xm_WSTRB;
    logic [N_PERIPH-1:0][1:0]        xm_BRESP, xm_RRESP;

    axil_master_bpi #(.DATA_W(DATA_W), .ADDR_W(ADDR_W), .PROT(PROT_INSTR)) u_fetch_lite_master (
        .ACLK, .ARESETn,
        .cmd_valid(fetch_lite_cmd_valid), .cmd_ready(fetch_lite_cmd_ready), .cmd_we(1'b0),
        .cmd_addr(fetch_lite_cmd_addr), .cmd_wdata('0), .cmd_wstrb('0),
        .rsp_valid(fetch_lite_rsp_valid), .rsp_rdata(fetch_lite_rsp_rdata), .rsp_err(fetch_lite_rsp_err),
        .AWVALID(xs_AWVALID[FETCH]), .AWREADY(xs_AWREADY[FETCH]), .AWADDR(xs_AWADDR[FETCH]), .AWPROT(xs_AWPROT[FETCH]),
        .WVALID(xs_WVALID[FETCH]), .WREADY(xs_WREADY[FETCH]), .WDATA(xs_WDATA[FETCH]), .WSTRB(xs_WSTRB[FETCH]),
        .BVALID(xs_BVALID[FETCH]), .BREADY(xs_BREADY[FETCH]), .BRESP(xs_BRESP[FETCH]),
        .ARVALID(xs_ARVALID[FETCH]), .ARREADY(xs_ARREADY[FETCH]), .ARADDR(xs_ARADDR[FETCH]), .ARPROT(xs_ARPROT[FETCH]),
        .RVALID(xs_RVALID[FETCH]), .RREADY(xs_RREADY[FETCH]), .RDATA(xs_RDATA[FETCH]), .RRESP(xs_RRESP[FETCH])
    );

    axil_master_bpi #(.DATA_W(DATA_W), .ADDR_W(ADDR_W), .PROT(PROT_DATA)) u_ls_lite_master (
        .ACLK, .ARESETn,
        .cmd_valid(ls_lite_cmd_valid), .cmd_ready(ls_lite_cmd_ready), .cmd_we(ls_lite_cmd_we),
        .cmd_addr(ls_lite_cmd_addr), .cmd_wdata(ls_lite_cmd_wdata), .cmd_wstrb(ls_lite_cmd_wstrb),
        .rsp_valid(ls_lite_rsp_valid), .rsp_rdata(ls_lite_rsp_rdata), .rsp_err(ls_lite_rsp_err),
        .AWVALID(xs_AWVALID[LS]), .AWREADY(xs_AWREADY[LS]), .AWADDR(xs_AWADDR[LS]), .AWPROT(xs_AWPROT[LS]),
        .WVALID(xs_WVALID[LS]), .WREADY(xs_WREADY[LS]), .WDATA(xs_WDATA[LS]), .WSTRB(xs_WSTRB[LS]),
        .BVALID(xs_BVALID[LS]), .BREADY(xs_BREADY[LS]), .BRESP(xs_BRESP[LS]),
        .ARVALID(xs_ARVALID[LS]), .ARREADY(xs_ARREADY[LS]), .ARADDR(xs_ARADDR[LS]), .ARPROT(xs_ARPROT[LS]),
        .RVALID(xs_RVALID[LS]), .RREADY(xs_RREADY[LS]), .RDATA(xs_RDATA[LS]), .RRESP(xs_RRESP[LS])
    );

    axil_xbar #(
        .N_M(N_M), .N_S(N_PERIPH), .ADDR_W(ADDR_W), .DATA_W(DATA_W), .SLAVE_BASE(SLAVE_BASE), .SLAVE_MASK(SLAVE_MASK)
    ) u_xbar (
        .ACLK, .ARESETn,
        .s_AWVALID(xs_AWVALID), .s_AWREADY(xs_AWREADY), .s_AWADDR(xs_AWADDR), .s_AWPROT(xs_AWPROT),
        .s_WVALID(xs_WVALID),   .s_WREADY(xs_WREADY),   .s_WDATA(xs_WDATA),   .s_WSTRB(xs_WSTRB),
        .s_BVALID(xs_BVALID),   .s_BREADY(xs_BREADY),   .s_BRESP(xs_BRESP),
        .s_ARVALID(xs_ARVALID), .s_ARREADY(xs_ARREADY), .s_ARADDR(xs_ARADDR), .s_ARPROT(xs_ARPROT),
        .s_RVALID(xs_RVALID),   .s_RREADY(xs_RREADY),   .s_RDATA(xs_RDATA),   .s_RRESP(xs_RRESP),
        .m_AWVALID(xm_AWVALID), .m_AWREADY(xm_AWREADY), .m_AWADDR(xm_AWADDR), .m_AWPROT(xm_AWPROT),
        .m_WVALID(xm_WVALID),   .m_WREADY(xm_WREADY),   .m_WDATA(xm_WDATA),   .m_WSTRB(xm_WSTRB),
        .m_BVALID(xm_BVALID),   .m_BREADY(xm_BREADY),   .m_BRESP(xm_BRESP),
        .m_ARVALID(xm_ARVALID), .m_ARREADY(xm_ARREADY), .m_ARADDR(xm_ARADDR), .m_ARPROT(xm_ARPROT),
        .m_RVALID(xm_RVALID),   .m_RREADY(xm_RREADY),   .m_RDATA(xm_RDATA),   .m_RRESP(xm_RRESP)
    );

    // ---- one slave BPI per peripheral ----------------------------------------
    for (genvar p = 0; p < N_PERIPH; p++) begin : gen_periph
        logic [ADDR_W-1:0] reg_addr;

        axil_slave_bpi #(.DATA_W(DATA_W), .ADDR_W(ADDR_W)) u_slave (
            .ACLK, .ARESETn,
            .AWVALID(xm_AWVALID[p]), .AWREADY(xm_AWREADY[p]), .AWADDR(xm_AWADDR[p]), .AWPROT(xm_AWPROT[p]),
            .WVALID(xm_WVALID[p]), .WREADY(xm_WREADY[p]), .WDATA(xm_WDATA[p]), .WSTRB(xm_WSTRB[p]),
            .BVALID(xm_BVALID[p]), .BREADY(xm_BREADY[p]), .BRESP(xm_BRESP[p]),
            .ARVALID(xm_ARVALID[p]), .ARREADY(xm_ARREADY[p]), .ARADDR(xm_ARADDR[p]), .ARPROT(xm_ARPROT[p]),
            .RVALID(xm_RVALID[p]), .RREADY(xm_RREADY[p]), .RDATA(xm_RDATA[p]), .RRESP(xm_RRESP[p]),
            .reg_addr(reg_addr), .reg_wdata(periph_wdata[p]), .reg_wstrb(periph_wstrb[p]),
            .reg_we(periph_we[p]), .reg_re(periph_re[p]), .reg_rdata(periph_rdata[p]), .reg_err(periph_err[p])
        );

        assign periph_addr[p] = reg_addr & ~SLAVE_MASK[32*p +: 32];
    end

endmodule
