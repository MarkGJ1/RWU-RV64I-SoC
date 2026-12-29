`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_bus_top_directed.sv : directed testbench for bus_top with 4 peripherals
//
// Files:  bus_top.sv, all BPIs, axil_xbar.sv, axil_skid.sv
//         generic_bram.sv, bpi_regfile_stub.sv, this file
// Top:    tb_bus_top_directed              (in Vivado: type "run all" in the Tcl console)
//
// The testbench plays the core (fetch and load/store stage) and the part of the QSPI
// that does not exist yet (copying a program into I-mem). Around bus_top there are:
//   I-mem, D-mem     generic_bram, 64 KB each
//   peripherals 0-3  bpi_regfile_stub: 3 registers, a read-only ID at 0x18,
//                    everything else in the window answers an error
//
// Checked: every link carries data to the right place and back, addresses and
// errors, five masters at the same time. The BPIs have their own, deeper testbenches.
//
// Signals are driven and sampled on the FALLING clock edge, the DUT changes on
// the rising edge, so they never race.
//
// Run (Verilator 5, from the repo root):
//   $ verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style --output-split-cfuncs 0 \
//       tb/bus-top/directed/tb_bus_top_directed.sv src/bus-top/bus_top.sv src/bus-axi4/*.sv \
//       src/bus-axil/*.sv --top-module tb_bus_top_directed
//   $ ./obj_dir/Vtb_bus_top_directed
// Note: Verilator 5.020 needs --output-split-cfuncs 0: without it the simulation crashes
// ("Illegal instruction"), because it splits the long test sequence before the fork.
// -----------------------------------------------------------------------------
module tb_bus_top_directed;

    localparam int NP = 4;                        // not the default, to test the parameter

    localparam logic [31:0] IMEM = 32'h0000_0000, DMEM = 32'h2000_0000;
    localparam logic [31:0] P0 = 32'h4000_0000, P1 = 32'h4000_1000, P2 = 32'h4000_2000, P3 = 32'h4001_0000;
    localparam logic [63:0] STUB_ID = 64'hC0DE_CAFE_0000_0018;

    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    // ---------------------------------------------------------------- core side
    logic        fetch_mem_cmd_valid = 0, fetch_mem_cmd_ready, fetch_mem_rd_valid, fetch_mem_rd_ready = 0;
    logic [31:0] fetch_mem_cmd_addr = 0;
    logic [7:0]  fetch_mem_cmd_len = 0;
    logic [63:0] fetch_mem_rd_data;
    logic        fetch_mem_rd_err, fetch_mem_rd_last, fetch_mem_rsp_valid, fetch_mem_rsp_err;

    logic        fetch_lite_cmd_valid = 0, fetch_lite_cmd_ready, fetch_lite_rsp_valid, fetch_lite_rsp_err;
    logic [31:0] fetch_lite_cmd_addr = 0;
    logic [63:0] fetch_lite_rsp_rdata;

    logic        ls_mem_cmd_valid = 0, ls_mem_cmd_ready, ls_mem_cmd_we = 0;
    logic [31:0] ls_mem_cmd_addr = 0;
    logic [7:0]  ls_mem_cmd_len = 0;
    logic        ls_mem_wr_valid = 0, ls_mem_wr_ready, ls_mem_rd_valid, ls_mem_rd_ready = 0;
    logic [63:0] ls_mem_wr_data = 0, ls_mem_rd_data;
    logic [7:0]  ls_mem_wr_strb = 0;
    logic        ls_mem_rd_err, ls_mem_rd_last, ls_mem_rsp_valid, ls_mem_rsp_err;

    logic        ls_lite_cmd_valid = 0, ls_lite_cmd_ready, ls_lite_cmd_we = 0, ls_lite_rsp_valid, ls_lite_rsp_err;
    logic [31:0] ls_lite_cmd_addr = 0;
    logic [63:0] ls_lite_cmd_wdata = 0, ls_lite_rsp_rdata;
    logic [7:0]  ls_lite_cmd_wstrb = 0;

    // ---------------------------------------------------------------- QSPI side
    logic        qspi_mem_cmd_valid = 0, qspi_mem_cmd_ready, qspi_mem_wr_valid = 0, qspi_mem_wr_ready;
    logic [31:0] qspi_mem_cmd_addr = 0;
    logic [15:0] qspi_mem_cmd_len = 0;
    logic [63:0] qspi_mem_wr_data = 0;
    logic [7:0]  qspi_mem_wr_strb = 8'hFF;
    logic        qspi_mem_rsp_valid, qspi_mem_rsp_err;

    // ---------------------------------------------------------------- peripherals, memories
    logic [NP-1:0][31:0] periph_addr;
    logic [NP-1:0][63:0] periph_wdata, periph_rdata;
    logic [NP-1:0][7:0]  periph_wstrb;
    logic [NP-1:0]       periph_we, periph_re, periph_err;

    logic        imem_en, imem_we, dmem_en, dmem_we;
    logic [12:0] imem_addr, dmem_addr;
    logic [63:0] imem_wdata, imem_rdata, dmem_wdata, dmem_rdata;
    logic [7:0]  imem_wstrb, dmem_wstrb;

    bus_top #(
        .N_PERIPH(NP),
        .SLAVE_BASE({P3, P2, P1, P0}),
        .SLAVE_MASK({32'hFFFF_0000, 32'hFFFF_F000, 32'hFFFF_F000, 32'hFFFF_F000})   // P3 has 64 KB
    ) dut (.ACLK(clk), .ARESETn(rstn), .*);

    generic_bram #(.MEM_ADDR_W(16)) u_imem (
        .ACLK(clk), .mem_en(imem_en), .mem_we(imem_we), .mem_addr(imem_addr),
        .mem_wdata(imem_wdata), .mem_wstrb(imem_wstrb), .mem_rdata(imem_rdata));
    generic_bram #(.MEM_ADDR_W(16)) u_dmem (
        .ACLK(clk), .mem_en(dmem_en), .mem_we(dmem_we), .mem_addr(dmem_addr),
        .mem_wdata(dmem_wdata), .mem_wstrb(dmem_wstrb), .mem_rdata(dmem_rdata));

    for (genvar p = 0; p < NP; p++) begin : g_periph
        bpi_regfile_stub u_stub (
            .clk, .ARESETn(rstn), .reg_addr(periph_addr[p]), .reg_wdata(periph_wdata[p]),
            .reg_wstrb(periph_wstrb[p]), .reg_we(periph_we[p]), .reg_re(periph_re[p]),
            .reg_rdata(periph_rdata[p]), .reg_err(periph_err[p]));
    end

    // ---------------------------------------------------------------- checking
    int errors = 0;
    int checks = 0;

    task automatic check(input logic ok, input string what);
        checks = checks + 1;
        if (ok === 1'b1) $display("ok    %6d ns  %s", $time, what);
        else begin
            errors = errors + 1;
            $display("FAIL  %6d ns  %s", $time, what);
        end
    endtask

    // The memory contents used everywhere: every word depends on its address.
    function automatic logic [63:0] pattern(input logic [31:0] addr);
        return {addr ^ 32'hA5A5_0000, ~addr};
    endfunction

    // ---------------------------------------------------------------- one task per command port
    // bad = number of wrong beats. err = the final result (rsp_err).

    // QSPI copies 'beats' words of pattern() into I-mem. gap = idle cycles between words.
    task automatic qspi_copy(input logic [31:0] addr, input int beats, input int gap, output logic err);
        qspi_mem_cmd_valid = 1;  qspi_mem_cmd_addr = addr;  qspi_mem_cmd_len = 16'(beats - 1);
        while (!qspi_mem_cmd_ready) @(negedge clk);
        @(negedge clk);  qspi_mem_cmd_valid = 0;
        for (int i = 0; i < beats; i++) begin
            repeat (gap) @(negedge clk);
            qspi_mem_wr_valid = 1;  qspi_mem_wr_data = pattern(addr + 8*i);
            while (!qspi_mem_wr_ready) @(negedge clk);
            @(negedge clk);  qspi_mem_wr_valid = 0;
        end
        while (!qspi_mem_rsp_valid) @(negedge clk);
        err = qspi_mem_rsp_err;
        @(negedge clk);
    endtask

    task automatic fetch_mem(input logic [31:0] addr, input int beats, output int bad, output logic err);
        bad = 0;
        fetch_mem_cmd_valid = 1;  fetch_mem_cmd_addr = addr;  fetch_mem_cmd_len = 8'(beats - 1);
        while (!fetch_mem_cmd_ready) @(negedge clk);
        @(negedge clk);  fetch_mem_cmd_valid = 0;
        fetch_mem_rd_ready = 1;
        for (int i = 0; i < beats; i++) begin
            while (!fetch_mem_rd_valid) @(negedge clk);
            if (fetch_mem_rd_data !== pattern(addr + 8*i) || fetch_mem_rd_last !== (i == beats-1)) bad = bad + 1;
            @(negedge clk);
        end
        fetch_mem_rd_ready = 0;
        while (!fetch_mem_rsp_valid) @(negedge clk);
        err = fetch_mem_rsp_err;
        @(negedge clk);
    endtask

    // Store 'beats' words: pattern() with every bit inverted, so D-mem differs from I-mem.
    task automatic store_mem(input logic [31:0] addr, input int beats, input logic [7:0] strb, output logic err);
        ls_mem_cmd_valid = 1;  ls_mem_cmd_we = 1;  ls_mem_cmd_addr = addr;  ls_mem_cmd_len = 8'(beats - 1);
        while (!ls_mem_cmd_ready) @(negedge clk);
        @(negedge clk);  ls_mem_cmd_valid = 0;
        for (int i = 0; i < beats; i++) begin
            ls_mem_wr_valid = 1;  ls_mem_wr_data = ~pattern(addr + 8*i);  ls_mem_wr_strb = strb;
            while (!ls_mem_wr_ready) @(negedge clk);
            @(negedge clk);  ls_mem_wr_valid = 0;
        end
        while (!ls_mem_rsp_valid) @(negedge clk);
        err = ls_mem_rsp_err;
        @(negedge clk);
    endtask

    task automatic load_mem(input logic [31:0] addr, input int beats, output int bad, output logic [63:0] last,
                            output logic err);
        bad = 0;
        ls_mem_cmd_valid = 1;  ls_mem_cmd_we = 0;  ls_mem_cmd_addr = addr;  ls_mem_cmd_len = 8'(beats - 1);
        while (!ls_mem_cmd_ready) @(negedge clk);
        @(negedge clk);  ls_mem_cmd_valid = 0;
        ls_mem_rd_ready = 1;
        for (int i = 0; i < beats; i++) begin
            while (!ls_mem_rd_valid) @(negedge clk);
            last = ls_mem_rd_data;
            if (ls_mem_rd_data !== ~pattern(addr + 8*i) || ls_mem_rd_last !== (i == beats-1)) bad = bad + 1;
            @(negedge clk);
        end
        ls_mem_rd_ready = 0;
        while (!ls_mem_rsp_valid) @(negedge clk);
        err = ls_mem_rsp_err;
        @(negedge clk);
    endtask

    task automatic ls_lite(input logic we, input logic [31:0] addr, input logic [63:0] wdata, input logic [7:0] strb,
                           output logic [63:0] rdata, output logic err);
        ls_lite_cmd_valid = 1;  ls_lite_cmd_we = we;  ls_lite_cmd_addr = addr;
        ls_lite_cmd_wdata = wdata;  ls_lite_cmd_wstrb = strb;
        while (!ls_lite_cmd_ready) @(negedge clk);
        @(negedge clk);  ls_lite_cmd_valid = 0;
        while (!ls_lite_rsp_valid) @(negedge clk);
        rdata = ls_lite_rsp_rdata;  err = ls_lite_rsp_err;
        @(negedge clk);
    endtask

    task automatic fetch_lite(input logic [31:0] addr, output logic [63:0] rdata, output logic err);
        fetch_lite_cmd_valid = 1;  fetch_lite_cmd_addr = addr;
        while (!fetch_lite_cmd_ready) @(negedge clk);
        @(negedge clk);  fetch_lite_cmd_valid = 0;
        while (!fetch_lite_rsp_valid) @(negedge clk);
        rdata = fetch_lite_rsp_rdata;  err = fetch_lite_rsp_err;
        @(negedge clk);
    endtask

    // ---------------------------------------------------------------- monitors
    int          n_we [0:NP-1];                   // writes seen by each peripheral
    logic [31:0] last_addr [0:NP-1];              // last offset seen by each peripheral
    int          n_imem = 0;                      // I-mem accesses
    initial for (int p = 0; p < NP; p++) begin n_we[p] = 0;  last_addr[p] = 'x; end
    always @(negedge clk) begin
        for (int p = 0; p < NP; p++) begin
            if (periph_we[p]) n_we[p] = n_we[p] + 1;
            if (periph_we[p] || periph_re[p]) last_addr[p] = periph_addr[p];
        end
        if (imem_en) n_imem = n_imem + 1;
    end

    // ---------------------------------------------------------------- the test
    int          bad, bad_a, bad_b, bad_c, bad_d, n_old;
    logic        err, err_a;
    logic [63:0] rd;

    initial begin
        repeat (3) @(negedge clk);
        check(!imem_en && !dmem_en && periph_we === '0 && periph_re === '0,
              "reset: no request on any output");
        rstn = 1;
        repeat (2) @(negedge clk);

        $display("--- 1. I-mem link: QSPI writes, fetch reads");
        qspi_copy(IMEM + 32'h0F00, 600, 0, err);
        check(!err, "QSPI copies 600 words, across a 4 KB boundary");
        fetch_mem(IMEM + 32'h0F00, 256, bad, err);
        check(!err && bad == 0, "fetch reads the first 256 words back");
        fetch_mem(IMEM + 32'h0F00 + 8*599, 1, bad, err);
        check(!err && bad == 0, "fetch reads the last word, single beat");

        $display("--- 2. D-mem link: load/store");
        n_old = n_imem;
        store_mem(DMEM + 32'h0F00, 16, 8'hFF, err);
        check(!err, "store 16 words");
        load_mem(DMEM + 32'h0F00, 16, bad, rd, err);
        check(!err && bad == 0, "load them back");
        store_mem(DMEM + 32'h2000, 1, 8'h0F, err);
        store_mem(DMEM + 32'h2000, 1, 8'hF0, err);
        store_mem(DMEM + 32'h2000, 1, 8'h00, err);
        load_mem(DMEM + 32'h2000, 1, bad, rd, err);
        check(!err && bad == 0, "one word stored in two halves, a store without strobes changes nothing");
        check(n_imem == n_old, "I-mem was not touched");
        fetch_mem(IMEM + 32'h0F00, 16, bad, err);
        check(!err && bad == 0, "I-mem still holds its data at the same offset");

        $display("--- 3. load/store to the peripherals");
        ls_lite(1, P0 + 32'h08, 64'h1111_0000_0000_0001, 8'hFF, rd, err);  check(!err, "write peripheral 0");
        ls_lite(1, P1 + 32'h08, 64'h2222_0000_0000_0002, 8'hFF, rd, err);  check(!err, "write peripheral 1");
        ls_lite(1, P2 + 32'h08, 64'h3333_0000_0000_0003, 8'hFF, rd, err);  check(!err, "write peripheral 2");
        ls_lite(1, P3 + 32'h08, 64'h4444_0000_0000_0004, 8'hFF, rd, err);  check(!err, "write peripheral 3");
        check(n_we[0] == 1 && n_we[1] == 1 && n_we[2] == 1 && n_we[3] == 1, "each peripheral got exactly one write");
        check(last_addr[0] === 32'h08 && last_addr[1] === 32'h08 && last_addr[2] === 32'h08 && last_addr[3] === 32'h08,
              "the peripherals see the offset, not the full address");
        ls_lite(0, P0 + 32'h08, 0, 0, rd, err);  check(!err && rd === 64'h1111_0000_0000_0001, "read peripheral 0");
        ls_lite(0, P1 + 32'h08, 0, 0, rd, err);  check(!err && rd === 64'h2222_0000_0000_0002, "read peripheral 1");
        ls_lite(0, P2 + 32'h08, 0, 0, rd, err);  check(!err && rd === 64'h3333_0000_0000_0003, "read peripheral 2");
        ls_lite(0, P3 + 32'h08, 0, 0, rd, err);  check(!err && rd === 64'h4444_0000_0000_0004, "read peripheral 3");
        ls_lite(0, P3 + 32'hF008, 0, 0, rd, err);
        check(err && last_addr[3] === 32'hF008, "the 64 KB window of peripheral 3 passes 16 address bits");

        $display("--- 4. a store narrower than the bus");
        ls_lite(1, P1 + 32'h08, 64'hFFFF_FFFF_FFFF_FFFF, 8'h0F, rd, err);  check(!err, "32-bit store to peripheral 1");
        ls_lite(0, P1 + 32'h08, 0, 0, rd, err);
        check(!err && rd === 64'h2222_0000_FFFF_FFFF, "only the lower half changed");

        $display("--- 5. fetch over the peripheral bus (path of the later XIP fetch)");
        fetch_lite(P0 + 32'h08, rd, err);  check(!err && rd === 64'h1111_0000_0000_0001, "fetch reads peripheral 0");
        fetch_lite(P3 + 32'h18, rd, err);  check(!err && rd === STUB_ID, "fetch reads the ID of peripheral 3");

        $display("--- 6. errors");
        ls_lite(1, P0 + 32'h18, 64'h0, 8'hFF, rd, err);  check(err, "write to a read-only peripheral register");
        n_old = n_we[0] + n_we[1] + n_we[2] + n_we[3];
        ls_lite(1, 32'h5000_0000, 64'h0, 8'hFF, rd, err);  check(err, "unmapped address, load/store on the peripheral bus");
        fetch_lite(32'h4000_3000, rd, err);                check(err, "unmapped address, fetch on the peripheral bus");
        check(n_we[0] + n_we[1] + n_we[2] + n_we[3] == n_old, "no slave saw the unmapped accesses");
        n_old = n_imem;
        fetch_mem(32'h0001_0000, 1, bad, err);             check(err, "fetch behind the end of I-mem");
        qspi_copy(32'h0001_0000, 4, 0, err);               check(err, "QSPI copy behind the end of I-mem");
        check(n_imem == n_old, "I-mem was not accessed");
        store_mem(IMEM + 32'h0F00, 1, 8'hFF, err);         check(err, "store to an I-mem address on the D-mem link");

        $display("--- 7. all five masters at the same time");
        bad_a = 0;  bad_b = 0;  bad_c = 0;  bad_d = 0;
        fork
            qspi_copy(IMEM + 32'h8000, 300, 1, err_a);
            begin                                             // fetch from the part copied in test 1
                for (int i = 0; i < 20; i++) begin
                    int b;  logic e;
                    fetch_mem(IMEM + 32'h0F00 + 64*i, 8, b, e);
                    bad_a = bad_a + b;  if (e) bad_a = bad_a + 1;
                end
            end
            begin
                for (int i = 0; i < 20; i++) begin
                    int b;  logic e;  logic [63:0] l;
                    store_mem(DMEM + 32'h4000 + 64*i, 8, 8'hFF, e);  if (e) bad_b = bad_b + 1;
                    load_mem (DMEM + 32'h4000 + 64*i, 8, b, l, e);
                    bad_b = bad_b + b;  if (e) bad_b = bad_b + 1;
                end
            end
            begin                                             // both use the same peripheral
                for (int i = 0; i < 40; i++) begin
                    logic e;  logic [63:0] d;
                    ls_lite(1, P0, 64'(i), 8'hFF, d, e);  if (e) bad_c = bad_c + 1;
                    ls_lite(0, P0, 0, 0, d, e);           if (e || d !== 64'(i)) bad_c = bad_c + 1;
                end
            end
            begin
                for (int i = 0; i < 40; i++) begin
                    logic e;  logic [63:0] d;
                    fetch_lite(P0 + 32'h18, d, e);  if (e || d !== STUB_ID) bad_d = bad_d + 1;
                end
            end
        join
        check(!err_a, "QSPI copy of 300 words finished");
        check(bad_a == 0, "fetch: 20 bursts from I-mem correct");
        check(bad_b == 0, "load/store: 20 bursts to and from D-mem correct");
        check(bad_c == 0, "load/store: 80 accesses to peripheral 0 correct");
        check(bad_d == 0, "fetch: 40 reads of peripheral 0 correct");
        fetch_mem(IMEM + 32'h8000, 256, bad, err);
        check(!err && bad == 0, "the words copied meanwhile are in I-mem");

        $display("--- 8. reset, then one access per link");
        rstn = 0;
        repeat (3) @(negedge clk);
        rstn = 1;
        fetch_mem(IMEM + 32'h0F00, 4, bad, err);      check(!err && bad == 0, "I-mem link works, contents kept");
        load_mem(DMEM + 32'h0F00, 4, bad, rd, err);   check(!err && bad == 0, "D-mem link works, contents kept");
        ls_lite(0, P0 + 32'h08, 0, 0, rd, err);       check(!err && rd === 64'h0, "peripheral register was reset");

        $display("");
        if (errors == 0) $display("PASS  tb_bus_top_directed: %0d checks", checks);
        else             $display("FAIL  tb_bus_top_directed: %0d of %0d checks failed", errors, checks);
        $finish;
    end

    initial begin
        #1000000;
        $display("FAIL  tb_bus_top_directed: timeout");
        $finish;
    end
endmodule
