// The slave BPI with the real generic_bram behind it, for the bounded check.
module formal_top_bram (
    input logic ACLK, ARESETn,
    input logic AWVALID, WVALID, WLAST, BREADY, ARVALID, RREADY, AWLOCK, ARLOCK,
    input logic [3:0] AWID, ARID, AWCACHE, ARCACHE, AWQOS, ARQOS, AWREGION, ARREGION,
    input logic [31:0] AWADDR, ARADDR,
    input logic [7:0] AWLEN, ARLEN, WSTRB,
    input logic [2:0] AWSIZE, ARSIZE, AWPROT, ARPROT,
    input logic [1:0] AWBURST, ARBURST,
    input logic [63:0] WDATA
);
    localparam int MEM_ADDR_W = 12;
    logic AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST, mem_en, mem_we;
    logic [3:0] BID, RID;
    logic [1:0] BRESP, RRESP;
    logic [63:0] RDATA, mem_wdata, mem_rdata;
    logic [7:0] mem_wstrb;
    logic [MEM_ADDR_W-4:0] mem_addr;
    axi4_mem_slave_bpi #(.MEM_ADDR_W(MEM_ADDR_W)) u_bpi (.*);
    generic_bram       #(.MEM_ADDR_W(MEM_ADDR_W)) u_ram (.*);
endmodule
