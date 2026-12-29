`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axi4_mem_slave_bpi_directed.sv : directed testbench for axi4_mem_slave_bpi
//
// Files:  axi4_mem_slave_bpi.sv  generic_bram.sv  tb_axi4_mem_slave_bpi_directed.sv
// Top:    tb_axi4_mem_slave_bpi_directed      (in Vivado: type "run all" in the Tcl console)
//
//   testbench (AXI4 master) --full AXI4--> axi4_mem_slave_bpi --mem_*--> generic_bram
//
// DUT setup: 64-bit data, 32-bit address, 4-bit ID, 8 KiB memory (two 4 KiB pages)
// at BASE = 0x1000_0000. Addresses outside 0x1000_0000..0x1000_1FFF -> SLVERR.
//
// How it works: two tasks, axi4_write() and axi4_read(), do one AXI4 burst each.
// Signals are driven and sampled on the FALLING clock edge, the DUT changes on the
// rising edge, so the testbench and the DUT never race. A handshake seen at a
// falling edge (VALID and READY both high) completes at the next rising edge.
//
// Reference model: a copy of the memory (ref_mem). The beat addresses and byte
// lanes of each burst are computed with the formulas of the AXI spec (IHI0022H,
// A3.4.1), independently of the DUT's own address logic. Every write beat that is
// accepted updates ref_mem; every read beat is compared with it (the whole 64-bit
// word, because the DUT documents that reads return the whole memory word).
//
// Per transaction it checks BRESP/RRESP, BID/RID, the number of R beats and RLAST
// on exactly the last one. A small monitor runs all the time and checks that
// BVALID/RVALID stay high with a stable payload until READY, and that no response
// comes without a request.
//
// Handshake knobs (module variables, set before a call, cleared by knobs_default):
//   aw_delay  cycles W is presented before AW      w_gap   idle cycles between W beats
//   b_delay   cycles BREADY stays low after W      r_delay cycles RREADY stays low at first
//   r_gap     RREADY low for this many cycles after every R beat
//
// Every transaction prints one line; the last line says PASS or FAIL.
//
// Run (Verilator 5):
//   $ verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
//       tb_axi4_mem_slave_bpi_directed.sv axi4_mem_slave_bpi.sv generic_bram.sv \
//       --top-module tb_axi4_mem_slave_bpi_directed
//   $ ./obj_dir/Vtb_axi4_mem_slave_bpi_directed        (+VCD writes tb.vcd)
// -----------------------------------------------------------------------------
module tb_axi4_mem_slave_bpi_directed;

    // ---------------------------------------------------------------- parameters
    localparam int              DW         = 64;
    localparam int              AW         = 32;
    localparam int              IW         = 4;
    localparam int              MEM_ADDR_W = 13;               // 8 KiB
    localparam logic [AW-1:0]   BASE       = 32'h1000_0000;
    localparam int              NB         = DW/8;             // bytes per word
    localparam int              LANE_W     = $clog2(NB);
    localparam int              MEM_WORDS  = 2**MEM_ADDR_W / NB;

    localparam logic [1:0] OKAY = 2'b00, SLVERR = 2'b10;
    localparam logic [1:0] FIXED = 2'b00, INCR = 2'b01, WRAP = 2'b10;

    // ---------------------------------------------------------------- clock, reset
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    int cyc = 0;                                  // rising edges since time 0
    always @(posedge clk) cyc <= cyc + 1;

    // ---------------------------------------------------------------- AXI4 bus
    logic            AWVALID = 0, WVALID = 0, WLAST = 0, BREADY = 0, ARVALID = 0, RREADY = 0;
    logic [IW-1:0]   AWID = '0, ARID = '0;
    logic [AW-1:0]   AWADDR = '0, ARADDR = '0;
    logic [7:0]      AWLEN = '0, ARLEN = '0;
    logic [2:0]      AWSIZE = '0, ARSIZE = '0;
    logic [1:0]      AWBURST = INCR, ARBURST = INCR;
    logic [DW-1:0]   WDATA = '0;
    logic [NB-1:0]   WSTRB = '0;
    logic            AWREADY, WREADY, BVALID, ARREADY, RVALID, RLAST;
    logic [IW-1:0]   BID, RID;
    logic [1:0]      BRESP, RRESP;
    logic [DW-1:0]   RDATA;

    // memory interface between the BPI and the memory
    logic                         mem_en, mem_we;
    logic [MEM_ADDR_W-LANE_W-1:0] mem_addr;
    logic [DW-1:0]                mem_wdata, mem_rdata;
    logic [NB-1:0]                mem_wstrb;

    axi4_mem_slave_bpi #(
        .DATA_W(DW), .ADDR_W(AW), .ID_W(IW), .MEM_ADDR_W(MEM_ADDR_W), .BASE_ADDR(BASE)
    ) dut (
        .ACLK(clk), .ARESETn(rstn),
        .AWVALID, .AWREADY, .AWID, .AWADDR, .AWLEN, .AWSIZE, .AWBURST,
        .AWLOCK(1'b0), .AWCACHE(4'b0000), .AWPROT(3'b000), .AWQOS(4'h0), .AWREGION(4'h0),
        .WVALID, .WREADY, .WDATA, .WSTRB, .WLAST,
        .BVALID, .BREADY, .BID, .BRESP,
        .ARVALID, .ARREADY, .ARID, .ARADDR, .ARLEN, .ARSIZE, .ARBURST,
        .ARLOCK(1'b0), .ARCACHE(4'b0000), .ARPROT(3'b100), .ARQOS(4'h0), .ARREGION(4'h0),
        .RVALID, .RREADY, .RID, .RDATA, .RRESP, .RLAST,
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    generic_bram #(.DATA_W(DW), .MEM_ADDR_W(MEM_ADDR_W)) u_mem (
        .ACLK(clk),
        .mem_en, .mem_we, .mem_addr, .mem_wdata, .mem_wstrb, .mem_rdata
    );

    initial if ($test$plusargs("VCD")) begin
        $dumpfile("tb.vcd");
        $dumpvars(0, tb_axi4_mem_slave_bpi_directed);
    end

    // ---------------------------------------------------------------- bookkeeping
    int errors = 0;
    int checks = 0;

    task automatic fail(input string msg);
        errors++;
        $display("  ERROR @%0t: %s", $time, msg);
    endtask

    task automatic check_true(input logic cond, input string what);
        checks++;
        if (cond === 1'b1) $display("ok   %s", what);
        else begin errors++; $display("FAIL %s", what); end
    endtask

    // ---------------------------------------------------------------- reference model
    logic [DW-1:0] ref_mem [0:MEM_WORDS-1];

    function automatic logic in_range(input logic [AW-1:0] a);
        return (a >> MEM_ADDR_W) == (BASE >> MEM_ADDR_W);
    endfunction

    function automatic int word_of(input logic [AW-1:0] a);
        return int'(a[MEM_ADDR_W-1:LANE_W]);
    endfunction

    // Address of beat n of a burst (IHI0022H A3.4.1)
    function automatic logic [AW-1:0] beat_addr(input logic [AW-1:0] start, input int len,
                                                input int size, input logic [1:0] burst, input int n);
        logic [AW-1:0] nbytes, aligned, total, lower, a;
        nbytes  = AW'(1) << size;
        aligned = (start / nbytes) * nbytes;
        case (burst)
            FIXED:   return start;
            WRAP: begin
                total = nbytes * AW'(len + 1);
                lower = (start / total) * total;
                a     = start + AW'(n) * nbytes;
                if (a >= lower + total) a = a - total;
                return a;
            end
            default: return (n == 0) ? start : aligned + AW'(n) * nbytes;
        endcase
    endfunction

    // Byte lanes that carry data for one beat at address a with size 'size'
    function automatic logic [NB-1:0] beat_lanes(input logic [AW-1:0] a, input int size);
        logic [AW-1:0] nbytes, aligned, word;
        logic [NB-1:0] s;
        int lo, hi;
        nbytes  = AW'(1) << size;
        aligned = (a / nbytes) * nbytes;
        word    = (a / NB) * NB;
        lo      = int'(a - word);
        hi      = int'(aligned + nbytes - 1 - word);
        s = '0;
        for (int i = 0; i < NB; i++) if (i >= lo && i <= hi) s[i] = 1'b1;
        return s;
    endfunction

    function automatic void ref_write(input logic [AW-1:0] a, input logic [DW-1:0] d,
                                      input logic [NB-1:0] s);
        int w = word_of(a);
        for (int i = 0; i < NB; i++) if (s[i]) ref_mem[w][8*i +: 8] = d[8*i +: 8];
    endfunction

    // write data of beat n: different in every beat and every burst
    function automatic logic [DW-1:0] beat_data(input logic [31:0] seed, input int n);
        return {seed ^ 32'(n), ~seed + 32'(n * 32'h0101_0101)};
    endfunction

    function automatic string burst_name(input logic [1:0] b);
        case (b) FIXED: return "FIXED"; INCR: return "INCR "; WRAP: return "WRAP "; default: return "RSVD "; endcase
    endfunction

    // (no "c ? str : str" in string arguments: it crashes xsim 2024.1)
    function automatic string resp_name(input logic [1:0] r);
        if (r == OKAY) return "OKAY";
        else           return "SLVERR";
    endfunction

    // ---------------------------------------------------------------- handshake knobs
    int aw_delay = 0, w_gap = 0, b_delay = 0, r_delay = 0, r_gap = 0;

    task automatic knobs_default();
        aw_delay = 0; w_gap = 0; b_delay = 0; r_delay = 0; r_gap = 0;
    endtask

    // ---------------------------------------------------------------- bus tasks
    // One write burst. W beat strobes = byte lanes of the beat AND strb_mask.
    // abort_after >= 0: stop after that many W beats (all of them if > len) and
    // return without taking the B response (used by the reset tests). cycles = first VALID to B handshake.
    task automatic axi4_write(input logic [IW-1:0] id, input logic [AW-1:0] addr, input int len,
                              input int size, input logic [1:0] burst, input logic [31:0] seed,
                              input logic [NB-1:0] strb_mask, input int abort_after,
                              output logic [1:0] resp, output logic [IW-1:0] bid, output int cycles);
        int c0;
        c0 = cyc;
        fork
            begin : aw_channel
                repeat (aw_delay) @(negedge clk);
                AWVALID = 1; AWID = id; AWADDR = addr; AWLEN = 8'(len); AWSIZE = 3'(size); AWBURST = burst;
                while (!AWREADY) @(negedge clk);
                @(negedge clk);                            // handshake happened
                AWVALID = 0;
            end
            begin : w_channel
                logic [AW-1:0] a;
                for (int n = 0; n <= len; n++) begin
                    if (n == abort_after) break;
                    if (n > 0) repeat (w_gap) begin WVALID = 0; @(negedge clk); end
                    a = beat_addr(addr, len, size, burst, n);
                    WVALID = 1; WDATA = beat_data(seed, n);
                    WSTRB  = beat_lanes(a, size) & strb_mask;
                    WLAST  = (n == len);
                    while (!WREADY) @(negedge clk);
                    if (in_range(addr)) ref_write(a, WDATA, WSTRB);   // beat is taken at the next edge
                    @(negedge clk);
                end
                WVALID = 0; WLAST = 0;
            end
        join
        resp = 'x; bid = 'x; cycles = 0;
        if (abort_after >= 0) return;
        repeat (b_delay) @(negedge clk);
        BREADY = 1;
        while (!BVALID) @(negedge clk);
        resp = BRESP; bid = BID; cycles = cyc - c0 + 1;
        @(negedge clk);                                    // B handshake done
        BREADY = 0;
    endtask

    // One read burst. Every beat is checked against ref_mem (if exp is OKAY).
    task automatic axi4_read(input logic [IW-1:0] id, input logic [AW-1:0] addr, input int len,
                             input int size, input logic [1:0] burst, input logic [1:0] exp,
                             output int bad_beats, output int cycles);
        int c0, n;
        logic last;
        c0 = cyc; bad_beats = 0; cycles = 0;
        fork
            begin : ar_channel
                ARVALID = 1; ARID = id; ARADDR = addr; ARLEN = 8'(len); ARSIZE = 3'(size); ARBURST = burst;
                while (!ARREADY) @(negedge clk);
                @(negedge clk);
                ARVALID = 0;
            end
            begin : r_channel
                logic [AW-1:0] a;
                n = 0;
                repeat (r_delay) @(negedge clk);
                forever begin
                    RREADY = 1;
                    while (!RVALID) @(negedge clk);
                    // RVALID and RREADY high: this beat is taken at the next edge
                    a    = beat_addr(addr, len, size, burst, n);
                    last = RLAST;
                    if (RID !== id) begin
                        bad_beats++; fail($sformatf("beat %0d: RID %0h, expected %0h", n, RID, id));
                    end
                    if (RRESP !== exp) begin
                        bad_beats++; fail($sformatf("beat %0d: RRESP %b, expected %b", n, RRESP, exp));
                    end
                    if (RLAST !== (n == len)) begin
                        bad_beats++; fail($sformatf("beat %0d of %0d: RLAST = %b", n, len + 1, RLAST));
                    end
                    if (exp == OKAY && RDATA !== ref_mem[word_of(a)]) begin
                        bad_beats++;
                        fail($sformatf("beat %0d @%h: RDATA %h, expected %h", n, a, RDATA, ref_mem[word_of(a)]));
                    end
                    if (n == len) cycles = cyc - c0 + 1;
                    n++;
                    @(negedge clk);
                    if (last === 1'b1 || n > len) break;   // RLAST, or one beat too many
                    if (r_gap > 0) begin RREADY = 0; repeat (r_gap) @(negedge clk); end
                end
                RREADY = 0;
            end
        join
    endtask

    // ---------------------------------------------------------------- check wrappers
    task automatic check_write(input logic [IW-1:0] id, input logic [AW-1:0] addr, input int len,
                               input int size, input logic [1:0] burst, input logic [31:0] seed,
                               input logic [NB-1:0] strb_mask, input logic [1:0] exp);
        logic [1:0] resp; logic [IW-1:0] bid; int cycles;
        axi4_write(id, addr, len, size, burst, seed, strb_mask, -1, resp, bid, cycles);
        checks++;
        if (resp === exp && bid === id)
            $display("ok   write id=%0h %s %0d beats x %0dB @%h strb&%h -> %s", id, burst_name(burst),
                     len + 1, 1 << size, addr, strb_mask, resp_name(exp));
        else begin
            errors++;
            $display("FAIL write id=%0h %s %0d beats x %0dB @%h: BRESP %b BID %0h, expected %b / %0h",
                     id, burst_name(burst), len + 1, 1 << size, addr, resp, bid, exp, id);
        end
    endtask

    task automatic check_read(input logic [IW-1:0] id, input logic [AW-1:0] addr, input int len,
                              input int size, input logic [1:0] burst, input logic [1:0] exp);
        int bad, cycles;
        axi4_read(id, addr, len, size, burst, exp, bad, cycles);
        checks++;
        if (bad == 0)
            $display("ok   read  id=%0h %s %0d beats x %0dB @%h -> %s", id, burst_name(burst),
                     len + 1, 1 << size, addr, resp_name(exp));
        else begin
            errors++;
            $display("FAIL read  id=%0h %s %0d beats x %0dB @%h: %0d bad beat checks", id,
                     burst_name(burst), len + 1, 1 << size, addr, bad);
        end
    endtask

    // latency of a burst with no stalls: N beats take N + 2 cycles (see the DUT header)
    task automatic check_latency(input int len);
        logic [1:0] resp; logic [IW-1:0] bid; int wc, rc, bad;
        axi4_write(4'h1, BASE + 32'h300, len, 3, INCR, 32'h7A7E_0000 + 32'(len), '1, -1, resp, bid, wc);
        axi4_read (4'h2, BASE + 32'h300, len, 3, INCR, OKAY, bad, rc);
        checks++;
        if (wc == len + 3 && rc == len + 3 && bad == 0 && resp == OKAY)
            $display("ok   %0d beats: write %0d cycles, read %0d cycles (N + 2)", len + 1, wc, rc);
        else begin
            errors++;
            $display("FAIL %0d beats: write %0d cycles, read %0d cycles, expected %0d", len + 1, wc, rc, len + 3);
        end
    endtask

    // ---------------------------------------------------------------- protocol monitor
    // Runs on the rising edge, when the TB inputs are stable and the DUT outputs
    // still hold the values of the ending cycle.
    logic          b_wait = 0, r_wait = 0;
    logic [IW-1:0] b_id_q, r_id_q;
    logic [1:0]    b_resp_q, r_resp_q;
    logic [DW-1:0] r_data_q;
    logic          r_last_q;
    int            wr_open = 0, rd_open = 0;      // accepted requests without a response yet

    always @(posedge clk) begin
        if (!rstn) begin
            b_wait = 0; r_wait = 0; wr_open = 0; rd_open = 0;
        end else begin
            if ($isunknown({AWREADY, WREADY, BVALID, ARREADY, RVALID}))
                fail("X on a handshake output");
            if (b_wait && !(BVALID && BID === b_id_q && BRESP === b_resp_q))
                fail("B channel changed while BVALID waited for BREADY");
            if (r_wait && !(RVALID && RID === r_id_q && RRESP === r_resp_q &&
                            RDATA === r_data_q && RLAST === r_last_q))
                fail("R channel changed while RVALID waited for RREADY");
            if (AWVALID && AWREADY) wr_open++;
            if (ARVALID && ARREADY) rd_open++;
            if (BVALID && wr_open == 0) fail("BVALID without an accepted write");
            if (RVALID && rd_open == 0) fail("RVALID without an accepted read");
            if (BVALID && BREADY)          wr_open--;
            if (RVALID && RREADY && RLAST) rd_open--;
            b_wait = BVALID && !BREADY;
            r_wait = RVALID && !RREADY;
            b_id_q = BID; b_resp_q = BRESP;
            r_id_q = RID; r_resp_q = RRESP; r_data_q = RDATA; r_last_q = RLAST;
        end
    end

    // ---------------------------------------------------------------- test sequence
    logic [1:0]    t_resp;
    logic [IW-1:0] t_bid;
    int            t_cyc, t_bad;
    logic [DW-1:0] saved;

    initial begin
        $display("tb_axi4_mem_slave_bpi_directed: 8 KiB at %h, 64-bit data", BASE);
        repeat (3) @(negedge clk);

        $display("--- 1. reset values");
        check_true(!AWREADY && !WREADY && !BVALID && !ARREADY && !RVALID && !RLAST,
                   "all handshake outputs low in reset");
        rstn = 1;
        repeat (2) @(negedge clk);
        check_true(!AWREADY && !WREADY && !BVALID && !ARREADY && !RVALID,
                   "still low after reset, bus idle");

        $display("--- 2. fill the whole memory with 256-beat INCR bursts, read it back");
        // also crosses from page 0 to page 1: burst 2 ends at 0x0FFF, burst 3 starts at 0x1000
        for (int i = 0; i < 4; i++)
            check_write(4'(i), BASE + 32'(i * 2048), 255, 3, INCR, 32'hF111_0000 + 32'(i), '1, OKAY);
        for (int i = 0; i < 4; i++)
            check_read (4'(i + 8), BASE + 32'(i * 2048), 255, 3, INCR, OKAY);

        $display("--- 3. single beats, IDs and byte strobes");
        check_write(4'hA, BASE + 32'h0040, 0, 3, INCR, 32'h0000_0A01, 8'hFF, OKAY);
        check_read (4'hB, BASE + 32'h0040, 0, 3, INCR, OKAY);
        check_write(4'hF, BASE + 32'h0048, 0, 3, INCR, 32'h0000_0A02, 8'h0F, OKAY);   // low half
        check_write(4'h0, BASE + 32'h0048, 0, 3, INCR, 32'h0000_0A03, 8'hA5, OKAY);   // odd bytes
        check_read (4'h5, BASE + 32'h0048, 0, 3, INCR, OKAY);
        saved = ref_mem[word_of(BASE + 32'h0050)];
        check_write(4'h3, BASE + 32'h0050, 0, 3, INCR, 32'h0000_0A04, 8'h00, OKAY);   // no strobes
        check_true(ref_mem[word_of(BASE + 32'h0050)] == saved, "model: WSTRB = 0 changes nothing");
        check_read (4'h3, BASE + 32'h0050, 0, 3, INCR, OKAY);
        check_read (4'h7, BASE + 32'h1FF8, 0, 3, INCR, OKAY);                         // last word

        $display("--- 4. INCR bursts of different lengths, both pages");
        check_write(4'h1, BASE + 32'h0100, 1,  3, INCR, 32'h1C00_0002, '1, OKAY);
        check_write(4'h2, BASE + 32'h0200, 2,  3, INCR, 32'h1C00_0003, '1, OKAY);
        check_write(4'h3, BASE + 32'h1100, 15, 3, INCR, 32'h1C00_0010, '1, OKAY);
        check_write(4'h4, BASE + 32'h1F80, 15, 3, INCR, 32'h1C00_0011, '1, OKAY);     // ends at the top
        check_read (4'h5, BASE + 32'h0100, 1,  3, INCR, OKAY);
        check_read (4'h6, BASE + 32'h0200, 2,  3, INCR, OKAY);
        check_read (4'h7, BASE + 32'h1100, 15, 3, INCR, OKAY);
        check_read (4'h8, BASE + 32'h1F80, 15, 3, INCR, OKAY);
        check_read (4'h9, BASE + 32'h1000, 63, 3, INCR, OKAY);                        // page 1 start

        $display("--- 5. narrow and unaligned transfers");
        check_write(4'h1, BASE + 32'h0400, 7, 0, INCR, 32'h0A00_0001, '1, OKAY);      // 8 bytes, 1 per beat
        check_read (4'h1, BASE + 32'h0400, 0, 3, INCR, OKAY);
        check_write(4'h2, BASE + 32'h0408, 3, 1, INCR, 32'h0A00_0002, '1, OKAY);      // 4 halfwords
        check_read (4'h2, BASE + 32'h0408, 0, 3, INCR, OKAY);
        check_write(4'h3, BASE + 32'h0413, 3, 2, INCR, 32'h0A00_0003, '1, OKAY);      // words, start 0x..13
        check_read (4'h3, BASE + 32'h0410, 1, 3, INCR, OKAY);
        check_write(4'h4, BASE + 32'h0425, 2, 3, INCR, 32'h0A00_0004, '1, OKAY);      // dwords, start 0x..25
        check_read (4'h4, BASE + 32'h0420, 2, 3, INCR, OKAY);
        check_read (4'h5, BASE + 32'h0402, 5, 0, INCR, OKAY);                         // narrow reads
        check_read (4'h6, BASE + 32'h0416, 4, 1, INCR, OKAY);
        check_read (4'h7, BASE + 32'h0423, 3, 2, INCR, OKAY);                         // unaligned read
        check_write(4'h8, BASE + 32'h0FFC, 0, 2, INCR, 32'h0A00_0008, '1, OKAY);      // top word of page 0
        check_read (4'h8, BASE + 32'h0FF0, 1, 3, INCR, OKAY);                         // ends at 0x0FFF (no 4 KB crossing)

        $display("--- 6. WRAP bursts");
        check_write(4'h1, BASE + 32'h0518, 1,  3, WRAP, 32'h3A00_0002, '1, OKAY);     // 2 beats: 0x18 then 0x10
        check_read (4'h1, BASE + 32'h0500, 3,  3, INCR, OKAY);
        check_write(4'h2, BASE + 32'h0530, 3,  3, WRAP, 32'h3A00_0004, '1, OKAY);     // 0x30 0x38 0x20 0x28
        check_read (4'h2, BASE + 32'h0520, 3,  3, INCR, OKAY);
        check_write(4'h3, BASE + 32'h0568, 7,  3, WRAP, 32'h3A00_0008, '1, OKAY);     // wraps at 0x80
        check_read (4'h3, BASE + 32'h0540, 7,  3, INCR, OKAY);
        check_write(4'h4, BASE + 32'h1678, 15, 3, WRAP, 32'h3A00_0010, '1, OKAY);     // 128-byte block, page 1
        check_read (4'h4, BASE + 32'h1600, 15, 3, INCR, OKAY);
        check_write(4'h5, BASE + 32'h0594, 7,  2, WRAP, 32'h3A00_0028, '1, OKAY);     // narrow: 32-byte block
        check_read (4'h5, BASE + 32'h0580, 3,  3, INCR, OKAY);
        check_read (4'h6, BASE + 32'h0538, 3,  3, WRAP, OKAY);                        // WRAP reads
        check_read (4'h7, BASE + 32'h167C, 15, 2, WRAP, OKAY);
        check_read (4'h8, BASE + 32'h1670, 15, 3, WRAP, OKAY);

        $display("--- 7. FIXED bursts");
        check_write(4'h1, BASE + 32'h0600, 3, 3, FIXED, 32'hF1C0_0001, '1, OKAY);     // last beat wins
        check_read (4'h1, BASE + 32'h0600, 0, 3, INCR,  OKAY);
        check_write(4'h2, BASE + 32'h0612, 3, 0, FIXED, 32'hF1C0_0002, '1, OKAY);     // one byte lane, 4 times
        check_read (4'h2, BASE + 32'h0610, 3, 3, FIXED, OKAY);                        // same word 4 times
        check_read (4'h3, BASE + 32'h0608, 15, 3, FIXED, OKAY);

        $display("--- 8. addresses outside the memory -> SLVERR, nothing written");
        saved = ref_mem[0];
        check_write(4'h9, BASE + 32'h2000, 3, 3, INCR, 32'hBAD0_0001, '1, SLVERR);    // just above (aliases word 0)
        check_write(4'hA, BASE - 32'h1000, 0, 3, INCR, 32'hBAD0_0002, '1, SLVERR);    // below
        check_write(4'hB, 32'h0000_0000,   7, 3, WRAP, 32'hBAD0_0003, '1, SLVERR);
        check_true(ref_mem[0] == saved, "model: error bursts not written");
        check_read (4'hC, BASE + 32'h0000, 3, 3, INCR, OKAY);                         // word 0 unchanged
        check_read (4'hD, BASE + 32'h2000, 3, 3, INCR, SLVERR);                       // 4 SLVERR beats, RLAST on 4th
        check_read (4'hE, 32'hFFFF_FFF8,   0, 3, INCR, SLVERR);
        check_read (4'hF, BASE + 32'h0040, 0, 3, INCR, OKAY);                         // error flag cleared

        $display("--- 9. slow master and gaps");
        b_delay = 5;  check_write(4'h1, BASE + 32'h0700, 3, 3, INCR, 32'h5100_0001, '1, OKAY); knobs_default();
        r_delay = 4;  check_read (4'h1, BASE + 32'h0700, 3, 3, INCR, OKAY);                    knobs_default();
        r_gap   = 2;  check_read (4'h2, BASE + 32'h0700, 7, 3, INCR, OKAY);                    knobs_default();
        r_gap   = 1;  check_read (4'h3, BASE + 32'h0708, 3, 3, WRAP, OKAY);                    knobs_default();
        w_gap   = 2;  check_write(4'h4, BASE + 32'h0740, 7, 3, INCR, 32'h5100_0004, '1, OKAY); knobs_default();
        aw_delay = 3; check_write(4'h5, BASE + 32'h0780, 3, 3, INCR, 32'h5100_0005, '1, OKAY); knobs_default();
        w_gap = 1; b_delay = 3;
                      check_write(4'h6, BASE + 32'h07C0, 7, 2, WRAP, 32'h5100_0006, '1, OKAY); knobs_default();
        r_delay = 2; r_gap = 3;
                      check_read (4'h7, BASE + 32'h0740, 15, 3, INCR, OKAY);                   knobs_default();

        $display("--- 10. AW and AR at the same time: write goes first");
        fork
            check_write(4'h1, BASE + 32'h0800, 3, 3, INCR, 32'hA4B0_0001, '1, OKAY);
            check_read (4'h2, BASE + 32'h0800, 3, 3, INCR, OKAY);                     // sees the new data
        join
        fork                                                                          // AR during a write
            begin
                w_gap = 2;
                check_write(4'h3, BASE + 32'h0840, 7, 3, INCR, 32'hA4B0_0002, '1, OKAY);
            end
            begin
                repeat (3) @(negedge clk);
                check_read (4'h4, BASE + 32'h0840, 7, 3, INCR, OKAY);                 // waits for the B
            end
        join
        knobs_default();
        fork                                                                          // AW during a read
            begin
                r_gap = 1;
                check_read (4'h5, BASE + 32'h0840, 7, 3, INCR, OKAY);
            end
            begin
                repeat (3) @(negedge clk);
                check_write(4'h6, BASE + 32'h0840, 7, 3, INCR, 32'hA4B0_0003, '1, OKAY);
            end
        join
        knobs_default();
        check_read (4'h7, BASE + 32'h0840, 7, 3, INCR, OKAY);

        $display("--- 11. latency without stalls");
        check_latency(0);
        check_latency(3);
        check_latency(15);

        $display("--- 12. reset in the middle of transactions");
        // (a) read burst with RREADY held low
        ARVALID = 1; ARID = 4'h1; ARADDR = BASE + 32'h0100; ARLEN = 8'd7; ARSIZE = 3'd3; ARBURST = INCR;
        while (!ARREADY) @(negedge clk);
        @(negedge clk);
        ARVALID = 0;
        while (!RVALID) @(negedge clk);
        repeat (2) @(negedge clk);
        check_true(RVALID === 1'b1, "RVALID waiting for RREADY");
        rstn = 0;
        repeat (2) @(negedge clk);
        check_true(!RVALID && !RLAST && !ARREADY, "reset ends the read burst");
        rstn = 1;
        repeat (2) @(negedge clk);
        check_read(4'h2, BASE + 32'h0100, 7, 3, INCR, OKAY);

        // (b) write response held back: all 4 beats sent, BREADY never raised
        axi4_write(4'h3, BASE + 32'h0900, 3, 3, INCR, 32'h4E50_0001, '1, 4, t_resp, t_bid, t_cyc);
        while (!BVALID) @(negedge clk);
        repeat (2) @(negedge clk);
        check_true(BVALID === 1'b1, "BVALID waiting for BREADY");
        rstn = 0;
        repeat (2) @(negedge clk);
        check_true(!BVALID && !AWREADY && !WREADY, "reset drops BVALID");
        rstn = 1;
        repeat (2) @(negedge clk);
        check_read(4'h4, BASE + 32'h0900, 3, 3, INCR, OKAY);   // the burst was written before the reset

        // (c) reset after 3 of 8 write beats: those 3 stay in memory (no RAM reset)
        axi4_write(4'h5, BASE + 32'h0A00, 7, 3, INCR, 32'h4E50_0002, '1, 3, t_resp, t_bid, t_cyc);
        rstn = 0;
        repeat (2) @(negedge clk);
        check_true(!AWREADY && !WREADY && !BVALID, "reset in the middle of a write burst");
        rstn = 1;
        repeat (2) @(negedge clk);
        check_read (4'h6, BASE + 32'h0A00, 7, 3, INCR, OKAY);  // 3 new words, 5 old ones
        check_write(4'h7, BASE + 32'h0A00, 7, 3, INCR, 32'h4E50_0003, '1, OKAY);
        check_read (4'h8, BASE + 32'h0A00, 7, 3, INCR, OKAY);

        repeat (5) @(negedge clk);
        $display("----------------------------------------------");
        if (errors == 0) $display("PASS: all %0d checks passed", checks);
        else             $display("FAIL: %0d errors in %0d checks", errors, checks);
        $finish;
    end

    // stop a hung test instead of simulating forever
    initial begin
        #2_000_000;
        $display("FAIL: timeout (the DUT or a task is stuck)");
        $finish;
    end

endmodule
