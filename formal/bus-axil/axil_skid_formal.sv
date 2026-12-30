// axil_skid_formal.sv : formal checker for axil_skid (REG = 1), bound into it
// The skid buffer is compared with a two-entry FIFO.
module axil_skid_formal #(parameter int W = 8) (
    input logic clk, rstn, in_valid, in_ready, out_valid, out_ready,
    input logic [W-1:0] in_data, out_data
);
    logic past = 1'b0, q_rst, q_iv, q_ir, q_ov, q_or;
    logic [W-1:0] q_id, q_od, f0, f1;          // f0 = oldest beat inside
    logic [1:0] n;                             // beats inside
    wire in_hs = in_valid && in_ready, out_hs = out_valid && out_ready;
    always_ff @(posedge clk) begin
        past <= 1'b1; q_rst <= rstn; q_iv <= in_valid; q_ir <= in_ready;
        q_ov <= out_valid; q_or <= out_ready; q_id <= in_data; q_od <= out_data;
        if (!rstn) n <= '0;
        else begin
            n <= n + 2'(in_hs) - 2'(out_hs);
            if (out_hs) f0 <= (n == 2'd2) ? f1 : in_data;
            else if (in_hs && n == '0) f0 <= in_data;
            if (in_hs) f1 <= in_data;
        end
        if (!past) assume (!rstn);
    end
    always_ff @(posedge clk) begin
        if (past && (!rstn || !q_rst)) my_reset_valid_low: assert (!out_valid);
        if (past && rstn) begin
            my_valid_iff_beats:  assert (out_valid == (n != '0));
            my_ready_iff_room:   assert (in_ready == (n != 2'd2) && n <= 2'd2);
            if (out_valid) my_data_in_order: assert (out_data == f0);
            if (n == 2'd2) inv_second_slot: assert (g_skid.skid_data == f1);
            if (q_rst && q_ov && !q_or) my_out_stable: assert (out_valid && out_data == q_od);
            if (q_rst && q_or) my_full_throughput: assert (in_ready);
        end
    end
endmodule
bind axil_skid axil_skid_formal #(.W(W)) u_formal (.*);
