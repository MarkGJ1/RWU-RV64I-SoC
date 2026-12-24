`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_axil_skid_directed.sv : short directed testbench for axil_skid
//
// Files:  axil_skid.sv  tb_axil_skid_directed.sv
// Top:    tb_axil_skid_directed           (in Vivado: type "run all" in the Tcl console)
//
//      in_valid, in_data  -->  [ skid register ] [ output register ]  -->  out_valid, out_data
//      in_ready           <--                                         <--  out_ready
//
// How it works: every call of cycle() is ONE clock cycle and prints ONE line. It sets the
// inputs, lets one rising edge happen, and compares the outputs with the expected values:
//
//      cycle(in_valid, in_data, out_ready,   in_ready, out_valid, out_data,   "what happens");
//            \______ we drive these ______/  \_ we expect these afterwards _/
//
// So each test below can be read like a waveform, one line per clock.
// Inputs change on the FALLING clock edge, the DUT changes on the rising edge, so they
// never race.
//
// This bench tests REG=1 (the real skid buffer). REG=0 (plain wires) and random traffic
// are tested in ../regression/tb_axil_skid.sv.
// -----------------------------------------------------------------------------
module tb_axil_skid_directed;

    // ---------------------------------------------------------------- clock, reset, signals
    logic clk  = 1'b0;
    logic rstn = 1'b0;
    initial forever #5 clk = ~clk;                // 100 MHz

    logic       in_valid = 0, out_ready = 0;      // driven by the testbench
    logic [7:0] in_data  = 0;
    logic       in_ready, out_valid;              // driven by the DUT
    logic [7:0] out_data;

    axil_skid #(.W(8), .REG(1'b1)) dut (
        .clk(clk), .rstn(rstn),
        .in_valid(in_valid),   .in_ready(in_ready),   .in_data(in_data),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data)
    );

    // ---------------------------------------------------------------- one clock cycle
    int errors = 0;
    int checks = 0;

    task automatic cycle(input logic v, input logic [7:0] d, input logic r,
                         input logic exp_in_ready, input logic exp_out_valid, input logic [7:0] exp_out_data,
                         input string what);
        logic ok;
        in_valid = v;  in_data = d;  out_ready = r;
        @(negedge clk);                           // one rising edge has happened
        ok = (in_ready === exp_in_ready) && (out_valid === exp_out_valid);
        if (exp_out_valid && out_data !== exp_out_data) ok = 0;    // data only matters while valid
        checks = checks + 1;
        if (ok) $write("ok   ");
        else begin
            errors = errors + 1;
            $write("FAIL ");
        end
        $display("%5t ns | in: valid %b data %h | out: ready %b | -> in_ready %b out_valid %b out_data %h | %s",
                 $time, v, d, r, in_ready, out_valid, out_data, what);
        if (!ok) $display("                expected                             -> in_ready %b out_valid %b out_data %h",
                          exp_in_ready, exp_out_valid, exp_out_data);
    endtask

    // ---------------------------------------------------------------- test sequence
    initial begin
        $timeformat(-9, 0, "", 5);                // print times in ns
        @(negedge clk);

        //    in: valid data   out: ready  | in_ready out_valid out_data
        $display("--- 1. reset");
        cycle(    0, 8'h00,         0,        1,       0,       8'h00, "in reset: empty");
        rstn = 1;
        cycle(    0, 8'h00,         0,        1,       0,       8'h00, "after reset: empty, ready for data");

        $display("--- 2. one value passes through in one clock");
        cycle(    1, 8'hA1,         1,        1,       1,       8'hA1, "A1 is in the output register");
        cycle(    0, 8'h00,         1,        1,       0,       8'h00, "A1 was taken, empty again");

        $display("--- 3. full speed: one value per clock");
        cycle(    1, 8'hB1,         1,        1,       1,       8'hB1, "B1 at the output");
        cycle(    1, 8'hB2,         1,        1,       1,       8'hB2, "B2 at the output");
        cycle(    1, 8'hB3,         1,        1,       1,       8'hB3, "B3 at the output");
        cycle(    0, 8'h00,         1,        1,       0,       8'h00, "empty again");

        $display("--- 4. the output stalls: the next value goes to the skid register");
        cycle(    1, 8'hC1,         0,        1,       1,       8'hC1, "C1 at the output, not taken");
        cycle(    1, 8'hC2,         0,        0,       1,       8'hC1, "C2 parked in the skid register, in_ready drops");
        cycle(    1, 8'hC3,         0,        0,       1,       8'hC1, "full: C3 has to wait, C1 is held");
        cycle(    1, 8'hC3,         1,        1,       1,       8'hC2, "C1 taken, C2 moves up, in_ready is back");
        cycle(    1, 8'hC3,         1,        1,       1,       8'hC3, "C2 taken, C3 accepted: nothing lost");
        cycle(    0, 8'h00,         1,        1,       0,       8'h00, "C3 taken, empty again");

        $display("--- 5. a stalled value is held when no new one comes");
        cycle(    1, 8'hD1,         0,        1,       1,       8'hD1, "D1 at the output, not taken");
        cycle(    0, 8'h00,         0,        1,       1,       8'hD1, "D1 is held");
        cycle(    0, 8'h00,         0,        1,       1,       8'hD1, "D1 is held");
        cycle(    0, 8'h00,         1,        1,       0,       8'h00, "D1 taken, empty again");

        $display("--- 6. reset while both registers are full");
        cycle(    1, 8'hE1,         0,        1,       1,       8'hE1, "E1 at the output");
        cycle(    1, 8'hE2,         0,        0,       1,       8'hE1, "E2 parked: both registers full");
        rstn = 0;
        cycle(    0, 8'h00,         0,        1,       0,       8'h00, "reset empties both");
        rstn = 1;
        cycle(    0, 8'h00,         1,        1,       0,       8'h00, "E1 and E2 do not come back");
        cycle(    1, 8'hF1,         1,        1,       1,       8'hF1, "works again after the reset");

        $display("----------------------------------------------");
        if (errors == 0) $display("PASS: all %0d checks passed", checks);
        else             $display("FAIL: %0d of %0d checks failed", errors, checks);
        $finish;
    end

    // stop a hung test instead of simulating forever
    initial begin
        #10000;
        $display("FAIL: timeout (the testbench is stuck)");
        $finish;
    end

endmodule
