`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axil_master_bpi_directed.sv : short directed testbench for axil_master_bpi
//
// Files:  axil_master_bpi.sv  tb_axil_master_bpi_directed.sv
// Top:    tb_axil_master_bpi_directed     (in Vivado: type "run all" in the Tcl console)
//
//      this testbench                 DUT                  this testbench
//      plays the CPU    --cmd/rsp-->  axil_master_bpi  --AXI4-Lite-->  plays the slave
//
// How it works: two tasks, do_write() and do_read(), walk through ONE transaction from
// top to bottom, in the order in which it happens on the bus:
//      step 1  CPU   gives the command            DUT: IDLE -> REQ
//      step 2  slave accepts the address (+data)  DUT: REQ  -> RESP
//      step 3  slave sends the response           DUT: RESP -> DONE
//      step 4  CPU   sees rsp_valid for 1 cycle   DUT: DONE -> IDLE
//
// Signals are driven and sampled on the FALLING clock edge, the DUT changes on the
// rising edge, so they never race. "@(negedge clk)" therefore means "let one rising
// edge happen, then look at the result".
// Every check prints one line with the time and the FSM state the DUT is in.
// -----------------------------------------------------------------------------
module tb_axil_master_bpi_directed;

    // ---------------------------------------------------------------- clock, reset
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    // ---------------------------------------------------------------- CPU side
    logic        cmd_valid = 0, cmd_we = 0;       // driven by the testbench
    logic [31:0] cmd_addr  = 0;
    logic [63:0] cmd_wdata = 0;
    logic [7:0]  cmd_wstrb = 0;
    logic        cmd_ready, rsp_valid, rsp_err;   // driven by the DUT
    logic [63:0] rsp_rdata;

    // ---------------------------------------------------------------- AXI4-Lite bus
    logic        awready = 0, wready = 0, bvalid = 0, arready = 0, rvalid = 0;  // testbench
    logic [1:0]  bresp = 0, rresp = 0;
    logic [63:0] rdata = 0;
    logic        awvalid, wvalid, bready, arvalid, rready;                      // DUT
    logic [31:0] awaddr, araddr;
    logic [2:0]  awprot, arprot;
    logic [63:0] wdata;
    logic [7:0]  wstrb;

    axil_master_bpi dut (
        .ACLK(clk), .ARESETn(rstn),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_we(cmd_we),
        .cmd_addr(cmd_addr), .cmd_wdata(cmd_wdata), .cmd_wstrb(cmd_wstrb),
        .rsp_valid(rsp_valid), .rsp_rdata(rsp_rdata), .rsp_err(rsp_err),
        .AWVALID(awvalid), .AWREADY(awready), .AWADDR(awaddr), .AWPROT(awprot),
        .WVALID(wvalid),   .WREADY(wready),   .WDATA(wdata),   .WSTRB(wstrb),
        .BVALID(bvalid),   .BREADY(bready),   .BRESP(bresp),
        .ARVALID(arvalid), .ARREADY(arready), .ARADDR(araddr), .ARPROT(arprot),
        .RVALID(rvalid),   .RREADY(rready),   .RDATA(rdata),   .RRESP(rresp)
    );

    // ---------------------------------------------------------------- checking
    localparam logic [1:0] OKAY = 2'b00, SLVERR = 2'b10, DECERR = 2'b11;

    int errors = 0;
    int checks = 0;

    function automatic string state_name();
        case (dut.state)
            2'b00:   return "IDLE";
            2'b01:   return "REQ ";
            2'b11:   return "RESP";
            2'b10:   return "DONE";
            default: return "??? ";
        endcase
    endfunction

    task automatic check(input logic ok, input string what);
        checks = checks + 1;
        if (ok === 1'b1)
            $display("ok    %5t ns  %s  %s", $time, state_name(), what);
        else begin
            errors = errors + 1;
            $display("FAIL  %5t ns  %s  %s", $time, state_name(), what);
        end
    endtask

    // ---------------------------------------------------------------- one write
    //   aw_delay, w_delay : cycles the slave waits before AWREADY / WREADY
    //   b_delay           : cycles the slave waits before BVALID
    //   resp              : the BRESP the slave answers with
    task automatic do_write(input logic [31:0] addr, input logic [63:0] data, input logic [7:0] strb,
                            input int aw_delay, input int w_delay, input int b_delay,
                            input logic [1:0] resp);
        $display("  write addr 0x%h data 0x%h strb 0x%h", addr, data, strb);

        // step 1: the CPU gives the command
        cmd_valid = 1; cmd_we = 1; cmd_addr = addr; cmd_wdata = data; cmd_wstrb = strb;
        while (!cmd_ready) @(negedge clk);
        @(negedge clk);                                    // command handshake done
        cmd_valid = 0; cmd_we = 0; cmd_addr = 0; cmd_wdata = 0; cmd_wstrb = 0;
        check(awvalid && wvalid && !arvalid, "command taken: AWVALID and WVALID high");
        check(awaddr === addr && wdata === data && wstrb === strb, "AWADDR, WDATA, WSTRB match the command");

        // step 2: the slave accepts AW and W, each after its own delay
        for (int i = 0; i <= aw_delay || i <= w_delay; i++) begin
            awready = (i == aw_delay);
            wready  = (i == w_delay);
            @(negedge clk);
            if (i == aw_delay) check(!awvalid, "slave took AW: AWVALID low");
            else if (i < aw_delay) check(awvalid && awaddr === addr, "slave not ready for AW: AWVALID and AWADDR held");
            if (i == w_delay)  check(!wvalid,  "slave took W: WVALID low");
            else if (i < w_delay) check(wvalid && wdata === data && wstrb === strb,
                                        "slave not ready for W: WVALID, WDATA, WSTRB held");
        end
        awready = 0; wready = 0;

        // step 3: the slave sends the response
        repeat (b_delay) @(negedge clk);
        check(bready && !rsp_valid, "waiting for the response: BREADY high");
        bvalid = 1; bresp = resp;
        @(negedge clk);                                    // B handshake done
        bvalid = 0; bresp = 0;

        // step 4: the CPU sees the result for exactly one cycle
        check(rsp_valid && !bready, "write finished: rsp_valid high, BREADY low");
        check(rsp_err === (resp != OKAY), "rsp_err matches BRESP");
        @(negedge clk);
        check(!rsp_valid && cmd_ready, "rsp_valid low again, ready for the next command");
    endtask

    // ---------------------------------------------------------------- one read
    //   ar_delay : cycles the slave waits before ARREADY
    //   r_delay  : cycles the slave waits before RVALID
    //   data     : the RDATA the slave answers with, resp : the RRESP
    task automatic do_read(input logic [31:0] addr, input int ar_delay, input int r_delay,
                           input logic [63:0] data, input logic [1:0] resp);
        $display("  read  addr 0x%h, slave answers 0x%h", addr, data);

        // step 1: the CPU gives the command
        cmd_valid = 1; cmd_we = 0; cmd_addr = addr;
        while (!cmd_ready) @(negedge clk);
        @(negedge clk);                                    // command handshake done
        cmd_valid = 0; cmd_addr = 0;
        check(arvalid && !awvalid && !wvalid, "command taken: ARVALID high");
        check(araddr === addr, "ARADDR matches the command");

        // step 2: the slave accepts AR after its delay
        repeat (ar_delay) begin
            @(negedge clk);
            check(arvalid && araddr === addr, "slave not ready for AR: ARVALID and ARADDR held");
        end
        arready = 1;
        @(negedge clk);                                    // AR handshake done
        arready = 0;
        check(!arvalid, "slave took AR: ARVALID low");

        // step 3: the slave sends the data
        repeat (r_delay) @(negedge clk);
        check(rready && !rsp_valid, "waiting for the data: RREADY high");
        rvalid = 1; rdata = data; rresp = resp;
        @(negedge clk);                                    // R handshake done
        rvalid = 0; rdata = 0; rresp = 0;

        // step 4: the CPU sees the result for exactly one cycle
        check(rsp_valid && !rready, "read finished: rsp_valid high, RREADY low");
        check(rsp_err === (resp != OKAY), "rsp_err matches RRESP");
        if (resp == OKAY) check(rsp_rdata === data, "rsp_rdata is the data the slave sent");
        @(negedge clk);
        check(!rsp_valid && cmd_ready, "rsp_valid low again, ready for the next command");
    endtask

    // ---------------------------------------------------------------- test sequence
    initial begin
        $timeformat(-9, 0, "", 5);                         // print times in ns

        $display("--- 1. reset");
        rstn = 0;
        repeat (3) @(negedge clk);
        check(!awvalid && !wvalid && !arvalid && !bready && !rready && !rsp_valid, "in reset: all outputs low");
        rstn = 1;
        repeat (2) @(negedge clk);
        check(cmd_ready, "after reset: ready for a command");

        //                addr    data                      strb   aw w  b  response
        $display("--- 2. one write, slave always fast");
        do_write(32'h08, 64'h0123_4567_89AB_CDEF, 8'hFF, 0, 0, 0, OKAY);

        //               addr   ar r  data                     response
        $display("--- 3. one read, slave always fast");
        do_read (32'h08, 0, 0, 64'h0123_4567_89AB_CDEF, OKAY);

        $display("--- 4. byte strobes are passed on");
        do_write(32'h10, 64'hFFFF_FFFF_FFFF_FFFF, 8'h0F, 0, 0, 0, OKAY);

        $display("--- 5. slave takes AW two cycles before W");
        do_write(32'h18, 64'hAAAA_0001, 8'hFF, 0, 2, 0, OKAY);

        $display("--- 6. slave takes W two cycles before AW");
        do_write(32'h20, 64'hBBBB_0002, 8'hFF, 2, 0, 0, OKAY);

        $display("--- 7. slow slave: late address accept, late response");
        do_write(32'h28, 64'hCCCC_0003, 8'hFF, 2, 2, 3, OKAY);
        do_read (32'h28, 2, 3, 64'hCCCC_0003, OKAY);

        $display("--- 8. error responses reach the CPU as rsp_err");
        do_write(32'h80, 64'h1, 8'hFF, 0, 0, 0, SLVERR);
        do_read (32'h80, 0, 0, 64'h0, DECERR);
        do_read (32'h08, 0, 0, 64'h5555, OKAY);            // rsp_err goes back to 0

        $display("----------------------------------------------");
        if (errors == 0) $display("PASS: all %0d checks passed", checks);
        else             $display("FAIL: %0d of %0d checks failed", errors, checks);
        $finish;
    end

    // stop a hung test instead of simulating forever
    initial begin
        #10000;
        $display("FAIL: timeout (the DUT or a task is stuck)");
        $finish;
    end

endmodule
