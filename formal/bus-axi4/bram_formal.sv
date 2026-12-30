// generic_bram behaves as the memory model used in the full proof: a read
// returns the last data written to that word, and the output holds otherwise.
// Proven for a 16-word memory; the RTL is the same for every depth.
module bram_formal (
    input logic ACLK, mem_en, mem_we,
    input logic [3:0] mem_addr, input logic [63:0] mem_wdata, input logic [7:0] mem_wstrb
);
    logic [63:0] mem_rdata;
    generic_bram #(.MEM_ADDR_W(7)) u_ram (.*);
    logic [3:0] f_word;                      // any word, picked at the start
    logic [63:0] f_data, q_rdata;
    logic [7:0] f_known = '0;
    logic q_en, q_rd_hit, past = 1'b0;
    logic [63:0] known_bits;
    always_comb for (int i = 0; i < 8; i++) known_bits[8*i +: 8] = {8{f_known[i]}};
    always_ff @(posedge ACLK) begin
        if (!past) f_word <= mem_wdata[3:0];
        past <= 1'b1; q_en <= mem_en; q_rdata <= mem_rdata;
        q_rd_hit <= past && mem_en && !mem_we && mem_addr == f_word;
        if (past && mem_en && mem_we && mem_addr == f_word)
            for (int i = 0; i < 8; i++)
                if (mem_wstrb[i]) begin f_data[8*i +: 8] <= mem_wdata[8*i +: 8]; f_known[i] <= 1'b1; end
        // the word inside the RAM; induction needs this relation
        inv_ram: assert (((u_ram.ram[f_word] ^ f_data) & known_bits) == '0);
        if (past && !q_en) bram_holds: assert (mem_rdata == q_rdata);
        if (past && q_rd_hit) bram_reads_back: assert (((mem_rdata ^ f_data) & known_bits) == '0);
    end
endmodule
