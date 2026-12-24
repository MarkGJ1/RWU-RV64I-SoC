`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axil_xbar_directed.sv : short directed testbench for axil_xbar (2 masters, 3 slaves)
//
// Files:  axil_xbar.sv  axil_skid.sv  tb_axil_xbar_directed.sv
// Top:    tb_axil_xbar_directed           (in Vivado: type "run all" in the Tcl console)
//
//      master 0  --\                 /-->  slave 0   0x4000_0000 .. 0x4000_0FFF
//                   >--  axil_xbar  <--->  slave 1   0x4000_1000 .. 0x4000_1FFF
//      master 1  --/                 \-->  slave 2   0x4000_2000 .. 0x4000_2FFF
//
// The testbench plays everything around the crossbar:
//   masters : the tasks do_write(m, ...) and do_read(m, ...) run one access of master m
//   slaves  : a small memory of 4 words each (see "the slaves"), they print what they get
//
// Port i of a crossbar bus sits in bits [i*W +: W], for example the address of master 1
// is s_AWADDR[1*32 +: 32]. s_ signals belong to the masters, m_ signals to the slaves.
//
// Signals are driven and sampled on the FALLING clock edge, the DUT changes on the rising
// edge, so they never race.
//
// Random traffic, protocol checks and reset during traffic: ../regression/tb_axil_xbar.sv
// -----------------------------------------------------------------------------
module tb_axil_xbar_directed;

    localparam logic [1:0] OKAY = 2'b00, SLVERR = 2'b10, DECERR = 2'b11;

    // ---------------------------------------------------------------- clock, reset
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    // ---------------------------------------------------------------- master side (s_)
    logic [1:0]      s_AWVALID = 0, s_WVALID = 0, s_BREADY = 0, s_ARVALID = 0, s_RREADY = 0;
    logic [2*32-1:0] s_AWADDR = 0, s_ARADDR = 0;
    logic [2*64-1:0] s_WDATA = 0;
    logic [1:0]      s_AWREADY, s_WREADY, s_BVALID, s_ARREADY, s_RVALID;
    logic [2*2-1:0]  s_BRESP, s_RRESP;
    logic [2*64-1:0] s_RDATA;

    // ---------------------------------------------------------------- slave side (m_)
    logic [2:0]      m_AWVALID, m_WVALID, m_BREADY, m_ARVALID, m_RREADY;
    logic [3*32-1:0] m_AWADDR, m_ARADDR;
    logic [3*64-1:0] m_WDATA;
    logic [3*8-1:0]  m_WSTRB;
    logic [2:0]      m_AWREADY = 0, m_WREADY = 0, m_BVALID = 0, m_ARREADY = 0, m_RVALID = 0;
    logic [3*2-1:0]  m_BRESP = 0, m_RRESP = 0;
    logic [3*64-1:0] m_RDATA = 0;

    axil_xbar dut (                               // default parameters: 2 masters, 3 slaves, map above
        .ACLK(clk), .ARESETn(rstn),
        .s_AWVALID(s_AWVALID), .s_AWREADY(s_AWREADY), .s_AWADDR(s_AWADDR), .s_AWPROT(6'b0),
        .s_WVALID(s_WVALID),   .s_WREADY(s_WREADY),   .s_WDATA(s_WDATA),   .s_WSTRB(16'hFFFF),
        .s_BVALID(s_BVALID),   .s_BREADY(s_BREADY),   .s_BRESP(s_BRESP),
        .s_ARVALID(s_ARVALID), .s_ARREADY(s_ARREADY), .s_ARADDR(s_ARADDR), .s_ARPROT(6'b0),
        .s_RVALID(s_RVALID),   .s_RREADY(s_RREADY),   .s_RDATA(s_RDATA),   .s_RRESP(s_RRESP),
        .m_AWVALID(m_AWVALID), .m_AWREADY(m_AWREADY), .m_AWADDR(m_AWADDR), .m_AWPROT(),
        .m_WVALID(m_WVALID),   .m_WREADY(m_WREADY),   .m_WDATA(m_WDATA),   .m_WSTRB(m_WSTRB),
        .m_BVALID(m_BVALID),   .m_BREADY(m_BREADY),   .m_BRESP(m_BRESP),
        .m_ARVALID(m_ARVALID), .m_ARREADY(m_ARREADY), .m_ARADDR(m_ARADDR), .m_ARPROT(),
        .m_RVALID(m_RVALID),   .m_RREADY(m_RREADY),   .m_RDATA(m_RDATA),   .m_RRESP(m_RRESP)
    );

    // ---------------------------------------------------------------- checking
    int errors = 0;
    int checks = 0;

    task automatic check(input logic ok, input string what);
        checks = checks + 1;
        if (ok === 1'b1) $display("ok    %5t ns  %s", $time, what);
        else begin
            errors = errors + 1;
            $display("FAIL  %5t ns  %s", $time, what);
        end
    endtask

    // ---------------------------------------------------------------- the slaves
    // Each slave handles one write and one read at a time: accept the request, wait
    // slave_delay cycles, answer with slave_resp.
    int          slave_delay = 0;
    logic [1:0]  slave_resp  = OKAY;

    logic [63:0] mem [0:2][0:3];                  // mem[slave][word], word = address bits 4:3
    int          accesses = 0;                    // requests that reached any slave
    logic [2:0]  busy_wr = 0;                     // slave is working on a write
    logic        saw_parallel = 0;                // slaves 0 and 2 were busy at the same time
    logic [63:0] wr_log [0:31];                   // data of all writes, in order of arrival
    int          wr_count = 0;

    always @(negedge clk) if (busy_wr[0] && busy_wr[2]) saw_parallel = 1;

    for (genvar s = 0; s < 3; s++) begin : g_slave
        // writes
        initial begin
            wait (rstn);
            forever begin
                while (!(m_AWVALID[s] && m_WVALID[s])) @(negedge clk);
                $display("      %5t ns      slave %0d gets write 0x%h data 0x%h", $time, s, m_AWADDR[32*s +: 32], m_WDATA[64*s +: 64]);
                busy_wr[s] = 1;
                accesses = accesses + 1;
                wr_log[wr_count % 32] = m_WDATA[64*s +: 64];
                wr_count = wr_count + 1;
                if (slave_resp == OKAY && m_WSTRB[8*s +: 8] === 8'hFF)
                    mem[s][m_AWADDR[32*s + 3 +: 2]] = m_WDATA[64*s +: 64];
                m_AWREADY[s] = 1;  m_WREADY[s] = 1;
                @(negedge clk);                   // AW and W handshakes done
                m_AWREADY[s] = 0;  m_WREADY[s] = 0;
                repeat (slave_delay) @(negedge clk);
                m_BVALID[s] = 1;  m_BRESP[2*s +: 2] = slave_resp;
                while (!m_BREADY[s]) @(negedge clk);
                @(negedge clk);                   // B handshake done
                m_BVALID[s] = 0;
                busy_wr[s] = 0;
            end
        end
        // reads
        initial begin
            wait (rstn);
            forever begin
                while (!m_ARVALID[s]) @(negedge clk);
                $display("      %5t ns      slave %0d gets read  0x%h", $time, s, m_ARADDR[32*s +: 32]);
                accesses = accesses + 1;
                m_RDATA[64*s +: 64] = mem[s][m_ARADDR[32*s + 3 +: 2]];
                m_ARREADY[s] = 1;
                @(negedge clk);                   // AR handshake done
                m_ARREADY[s] = 0;
                repeat (slave_delay) @(negedge clk);
                m_RVALID[s] = 1;  m_RRESP[2*s +: 2] = slave_resp;
                while (!m_RREADY[s]) @(negedge clk);
                @(negedge clk);                   // R handshake done
                m_RVALID[s] = 0;
            end
        end
    end

    // ---------------------------------------------------------------- the masters
    // One write of master m: send AW and W, wait for B, check the response.
    task automatic do_write(input int m, input logic [31:0] addr, input logic [63:0] data, input logic [1:0] exp_resp);
        logic aw_ok, w_ok;
        $display("      %5t ns  master %0d writes 0x%h data 0x%h", $time, m, addr, data);
        s_AWVALID[m] = 1;  s_AWADDR[32*m +: 32] = addr;
        s_WVALID[m]  = 1;  s_WDATA[64*m +: 64]  = data;
        while (s_AWVALID[m] || s_WVALID[m]) begin           // drop each VALID after its handshake
            aw_ok = s_AWREADY[m];  w_ok = s_WREADY[m];
            @(negedge clk);
            if (aw_ok) s_AWVALID[m] = 0;
            if (w_ok)  s_WVALID[m]  = 0;
        end
        s_BREADY[m] = 1;
        while (!s_BVALID[m]) @(negedge clk);
        check(s_BRESP[2*m +: 2] === exp_resp, $sformatf("master %0d write done, BRESP = %b", m, s_BRESP[2*m +: 2]));
        @(negedge clk);                                     // B handshake done
        s_BREADY[m] = 0;
    endtask

    // One read of master m: send AR, wait for R, check response and data.
    task automatic do_read(input int m, input logic [31:0] addr, input logic [63:0] exp_data, input logic [1:0] exp_resp);
        logic ar_ok;
        $display("      %5t ns  master %0d reads  0x%h", $time, m, addr);
        s_ARVALID[m] = 1;  s_ARADDR[32*m +: 32] = addr;
        while (s_ARVALID[m]) begin
            ar_ok = s_ARREADY[m];
            @(negedge clk);
            if (ar_ok) s_ARVALID[m] = 0;
        end
        s_RREADY[m] = 1;
        while (!s_RVALID[m]) @(negedge clk);
        check(s_RRESP[2*m +: 2] === exp_resp && (exp_resp != OKAY || s_RDATA[64*m +: 64] === exp_data),
              $sformatf("master %0d read done, RRESP = %b, RDATA = 0x%h", m, s_RRESP[2*m +: 2], s_RDATA[64*m +: 64]));
        @(negedge clk);                                     // R handshake done
        s_RREADY[m] = 0;
    endtask

    // ---------------------------------------------------------------- test sequence
    int n;                                        // value of a counter before a test

    initial begin
        $timeformat(-9, 0, "", 5);                // print times in ns

        $display("--- 1. reset");
        repeat (3) @(negedge clk);
        check(m_AWVALID === 0 && m_WVALID === 0 && m_ARVALID === 0 && s_BVALID === 0 && s_RVALID === 0,
              "in reset: every VALID output low");
        rstn = 1;
        repeat (2) @(negedge clk);

        $display("--- 2. address decoding: master 0 reaches each slave");
        do_write(0, 32'h4000_0000, 64'hA0, OKAY);
        do_write(0, 32'h4000_1000, 64'hA1, OKAY);
        do_write(0, 32'h4000_2000, 64'hA2, OKAY);
        check(mem[0][0] === 64'hA0 && mem[1][0] === 64'hA1 && mem[2][0] === 64'hA2, "each write landed in the right slave");
        do_read (0, 32'h4000_0000, 64'hA0, OKAY);
        do_read (0, 32'h4000_1000, 64'hA1, OKAY);
        do_read (0, 32'h4000_2000, 64'hA2, OKAY);

        $display("--- 3. address decoding: master 1 reaches each slave");
        do_write(1, 32'h4000_0008, 64'hB0, OKAY);
        do_write(1, 32'h4000_1008, 64'hB1, OKAY);
        do_write(1, 32'h4000_2008, 64'hB2, OKAY);
        check(mem[0][1] === 64'hB0 && mem[1][1] === 64'hB1 && mem[2][1] === 64'hB2, "each write landed in the right slave");
        do_read (1, 32'h4000_0008, 64'hB0, OKAY);
        do_read (1, 32'h4000_1008, 64'hB1, OKAY);
        do_read (1, 32'h4000_2008, 64'hB2, OKAY);

        $display("--- 4. different slaves: master 1 does not have to wait for master 0");
        slave_delay = 5;
        saw_parallel = 0;
        fork
            do_write(0, 32'h4000_0010, 64'hC0, OKAY);
            begin
                repeat (3) @(negedge clk);        // master 0 is already waiting for slave 0
                do_write(1, 32'h4000_2010, 64'hC1, OKAY);
            end
        join
        check(saw_parallel, "slaves 0 and 2 were busy at the same time");
        slave_delay = 0;

        $display("--- 5. both masters at once, same slave: whoever had the slave last has to wait (round robin)");
        do_write(0, 32'h4000_1010, 64'hD0, OKAY);           // master 0 had slave 1 last
        n = wr_count;
        fork
            do_write(0, 32'h4000_1010, 64'hD0, OKAY);
            do_write(1, 32'h4000_1018, 64'hD1, OKAY);
        join
        check(wr_count == n + 2 && wr_log[n] === 64'hD1 && wr_log[n+1] === 64'hD0, "master 1 went first, then master 0");
        do_write(1, 32'h4000_1018, 64'hD1, OKAY);           // master 1 had slave 1 last
        n = wr_count;
        fork
            do_write(0, 32'h4000_1010, 64'hD0, OKAY);
            do_write(1, 32'h4000_1018, 64'hD1, OKAY);
        join
        check(wr_count == n + 2 && wr_log[n] === 64'hD0 && wr_log[n+1] === 64'hD1, "master 0 went first, then master 1");

        $display("--- 6. both masters read the same slave at once: each gets its own data");
        fork
            do_read(0, 32'h4000_1000, 64'hA1, OKAY);
            do_read(1, 32'h4000_1008, 64'hB1, OKAY);
        join

        $display("--- 7. unmapped address: the crossbar itself answers DECERR");
        n = accesses;
        do_write(0, 32'h4000_3000, 64'hDEAD, DECERR);       // first address after slave 2
        do_read (0, 32'h4000_3000, 64'h0,    DECERR);
        do_write(1, 32'h0000_0000, 64'hDEAD, DECERR);
        do_read (1, 32'h0000_0000, 64'h0,    DECERR);
        check(accesses == n, "no slave saw any of these accesses");

        $display("--- 8. an error from a slave is passed on to the master");
        slave_resp = SLVERR;
        do_write(0, 32'h4000_0000, 64'hDEAD, SLVERR);
        do_read (1, 32'h4000_2008, 64'h0,    SLVERR);
        slave_resp = OKAY;
        do_read (0, 32'h4000_0000, 64'hA0, OKAY);           // works again, old data still there

        $display("----------------------------------------------");
        if (errors == 0) $display("PASS: all %0d checks passed", checks);
        else             $display("FAIL: %0d of %0d checks failed", errors, checks);
        $finish;
    end

    // stop a hung test instead of simulating forever
    initial begin
        #20000;
        $display("FAIL: timeout (the DUT or a task is stuck)");
        $finish;
    end

endmodule
