`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// generic_bram.sv : generic single-port synchronous memory with byte enables
//
// Stand-in for I-mem and D-mem until the real memories are known. Its ports
// match the memory interface of axi4_mem_slave_bpi one to one.
//
//   mem_en = 1, mem_we = 0   read: mem_rdata is valid after the clock edge
//   mem_en = 1, mem_we = 1   write the bytes selected by mem_wstrb
//   mem_en = 0               nothing happens, mem_rdata holds its value
//
// mem_rdata is don't care after a write, until the next read. There is no
// reset, because block RAM contents cannot be reset. Written in the usual
// byte-enable RAM style so that synthesis maps it to block RAM.
// INIT_FILE: optional hex file ($readmemh, one DATA_W-bit word per line).
// -----------------------------------------------------------------------------
module generic_bram #(
    parameter int DATA_W     = 64,
    parameter int MEM_ADDR_W = 16,      // log2(size in bytes): 16 = 64 KB
    parameter     INIT_FILE  = ""
) (
    input  logic                                    ACLK,
    input  logic                                    mem_en,
    input  logic                                    mem_we,
    input  logic [MEM_ADDR_W-$clog2(DATA_W/8)-1:0]  mem_addr,   // word address
    input  logic [DATA_W-1:0]                       mem_wdata,
    input  logic [DATA_W/8-1:0]                     mem_wstrb,
    output logic [DATA_W-1:0]                       mem_rdata
);

    localparam int DEPTH = 2**MEM_ADDR_W / (DATA_W/8);

    (* ram_style = "block" *) logic [DATA_W-1:0] ram [0:DEPTH-1];

    logic [DATA_W/8-1:0] byte_we;
    assign byte_we = mem_we ? mem_wstrb : '0;

    if (INIT_FILE != "") begin : gen_init
        initial $readmemh(INIT_FILE, ram);
    end

    always_ff @(posedge ACLK)
        if (mem_en) begin
            for (int i = 0; i < DATA_W/8; i++)
                if (byte_we[i]) ram[mem_addr][8*i +: 8] <= mem_wdata[8*i +: 8];
            if (byte_we == '0) mem_rdata <= ram[mem_addr];
        end

endmodule
