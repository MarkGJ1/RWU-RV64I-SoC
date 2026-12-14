`timescale 1ns/1ps


module tb_qspi_top;


// --------------------------------------------------
// 1. TESTBENCH SIGNALS
// --------------------------------------------------

logic clk = 1'b0;
logic rst_n = 1'b0;

logic [31:0] awaddr, wdata, araddr;
logic awvalid, wvalid, bready;
logic arvalid, rready;

logic [3:0] wstrb;

wire awready, wready;
wire bvalid, arready, rvalid;

wire [1:0] bresp, rresp;
wire [31:0] rdata;

wire cs_n, sclk, irq;

tri [3:0] io;

// Behavioural Flash model
logic flash_drive;
logic [3:0] flash_io;

assign io = flash_drive ? flash_io : 4'bzzzz;


// --------------------------------------------------
// 2. DUT INSTANTIATION
// --------------------------------------------------

qspi_top #(
.FIFO_DEPTH(4),
.DUMMY_CYCLES(2),
.CLKS_PER_SCLK_HALF(1)
) dut (
.clk(clk),
.rst_n(rst_n),

.s_axi_awaddr(awaddr),
.s_axi_awvalid(awvalid),
.s_axi_awready(awready),

.s_axi_wdata(wdata),
.s_axi_wstrb(wstrb),
.s_axi_wvalid(wvalid),
.s_axi_wready(wready),

.s_axi_bresp(bresp),
.s_axi_bvalid(bvalid),
.s_axi_bready(bready),

.s_axi_araddr(araddr),
.s_axi_arvalid(arvalid),
.s_axi_arready(arready),

.s_axi_rdata(rdata),
.s_axi_rresp(rresp),
.s_axi_rvalid(rvalid),
.s_axi_rready(rready),

.qspi_cs_n(cs_n),
.qspi_sclk(sclk),
.qspi_io(io),

.irq(irq)
);

initial begin
    $monitor(
        "[%0t] FSM_STATE=%0d | CS_N=%b | SCLK=%b | BUSY=%b | DONE=%b | DONE_PULSE=%b | TX_COUNT=%0d | PHASE=%0d",
        $time,
        dut.state,
        cs_n,
        sclk,
        dut.busy,
        dut.done_sticky,
        dut.done_pulse,
        dut.tx_count,
        dut.phase_count
    );
end


// --------------------------------------------------
// 3. SYSTEM CLOCK
// --------------------------------------------------

always #5 clk = ~clk;  // 100 MHz

// --------------------------------------------------
// 4. SIMPLE FLASH MODEL
// --------------------------------------------------

// For READ operations, Flash continuously returns
// nibble 1010. Expected 64-bit word:
// AAAAAAAAAAAAAAAA

initial begin
flash_drive = 1'b0;
flash_io = 4'hA;
end

// Wait until controller releases IO lines.
always @(negedge dut.io_oe) begin
if (!cs_n)
flash_drive = 1'b1;
end

// Release Flash bus after transaction.
always @(posedge cs_n) begin
flash_drive = 1'b0;
end

// --------------------------------------------------
// 5. AXI WRITE TASK
// --------------------------------------------------

task automatic axi_write(
input logic [31:0] address,
input logic [31:0] data
);
begin
@(negedge clk);

awaddr  = address;
wdata   = data;
wstrb   = 4'hF;

awvalid = 1'b1;
wvalid  = 1'b1;
bready  = 1'b0;

wait(awready && wready);

@(negedge clk);

awvalid = 1'b0;
wvalid  = 1'b0;

wait(bvalid);

@(negedge clk);
bready = 1'b1;

@(negedge clk);
bready = 1'b0;
end
endtask

// --------------------------------------------------
// 6. AXI READ TASK
// --------------------------------------------------


task automatic axi_read(
    input logic [31:0] address,
    output logic [31:0] data
);
begin
    @(negedge clk);

    araddr  = address;
    arvalid = 1'b1;
    rready  = 1'b0;

    $display("[%0t] DEBUG: Waiting for ARREADY", $time);

    wait (arready === 1'b1);

    @(posedge clk);
    $display("[%0t] DEBUG: ARREADY handshake", $time);

    @(negedge clk);
    arvalid = 1'b0;

    $display("[%0t] DEBUG: Waiting for RVALID", $time);

    wait (rvalid === 1'b1);

    $display("[%0t] DEBUG: RVALID received", $time);
    $display("[%0t] DEBUG: Current RDATA = %08h", $time, rdata);

    @(negedge clk);

    $display("[%0t] DEBUG: Negative clock edge detected", $time);

    data = rdata;
    rready = 1'b1;

    $display("[%0t] DEBUG: Read data captured = %08h", $time, data);

    @(posedge clk);

    $display("[%0t] DEBUG: Read response handshake", $time);

    @(negedge clk);
    rready = 1'b0;

    $display("[%0t] DEBUG: AXI READ completed", $time);

end
endtask

// --------------------------------------------------
// 7. TEST VARIABLES
// --------------------------------------------------

logic [31:0] status;
logic [31:0] rx_low;
logic [31:0] rx_high;

logic [63:0] received_data;

// --------------------------------------------------
// 8. MAIN TEST SEQUENCE
// --------------------------------------------------

initial begin

// Initial values
awaddr  = 0;
wdata   = 0;
araddr  = 0;

awvalid = 0;
wvalid  = 0;
bready  = 0;

arvalid = 0;
rready  = 0;

wstrb = 4'hF;

// ----------------------------------------------
// TEST 1: RESET
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 1: RESET");
$display("--------------------------------");

repeat(5) @(negedge clk);
rst_n = 1'b1;

repeat(3) @(negedge clk);

if (cs_n !== 1'b1)
$fatal(1, "FAIL: CS not inactive after reset");

$display("PASS: Reset completed");

// ----------------------------------------------
// TEST 2: CONFIGURE REGISTERS
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 2: REGISTER CONFIGURATION");
$display("--------------------------------");

axi_write(32'h04, 32'h00000032);

axi_write(32'h08, 32'h00001234);
axi_write(32'h0C, 32'h00000000);

$display("Command and address configured");

// ----------------------------------------------
// TEST 3: LOAD TX FIFO
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 3: TX FIFO");
$display("--------------------------------");

axi_write(32'h10, 32'hA5A55A5A);
axi_write(32'h14, 32'h1234ABCD);

$display("TX FIFO loaded with:");
$display("0x1234ABCD_A5A55A5A");

// ----------------------------------------------
// TEST 4: QSPI WRITE
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 4: QSPI WRITE");
$display("--------------------------------");

// CTRL[1] = WRITE
// CTRL[0] = START

axi_write(32'h00, 32'h00000003);

wait(cs_n == 1'b0);
$display("CS activated: WRITE transaction started");

wait(cs_n == 1'b1);

// Wait for complete FSM termination.
wait(dut.state == 3'd0);
wait(dut.done_sticky == 1'b1);

repeat (2) @(posedge clk);
@(negedge clk);

$display("[%0t] DEBUG: FSM state = %0d",
         $time, dut.state);

$display("[%0t] DEBUG: BUSY = %b, DONE = %b",
         $time, dut.busy, dut.done_sticky);

$display("WRITE transaction finished");

axi_read(32'h20, status);

$display("WRITE STATUS = 0x%08h", status);

if (status[3] !== 1'b1)
    $fatal(1, "FAIL: WRITE DONE bit not set");

$display("PASS: WRITE transaction completed");
// ----------------------------------------------
// TEST 5: QSPI READ
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 5: QSPI READ");
$display("--------------------------------");

axi_write(32'h04, 32'h000000EB);

// CTRL[1] = 0: READ
// CTRL[0] = 1: START

axi_write(32'h00, 32'h00000001);

wait(cs_n == 1'b0);
$display("CS activated: READ transaction started");

wait(cs_n == 1'b1);

wait(dut.busy == 1'b0);

@(negedge clk);

$display("READ transaction finished");

// ----------------------------------------------
// TEST 6: DONE STATUS
// ----------------------------------------------

axi_read(32'h20, status);

$display("READ STATUS = 0x%08h", status);

if (status[3] !== 1'b1)
$fatal(1, "FAIL: READ DONE bit not set");

$display("PASS: READ DONE status verified");

// ----------------------------------------------
// TEST 7: RX FIFO READ
// ----------------------------------------------

$display("--------------------------------");
$display("TEST 7: RX FIFO");
$display("--------------------------------");

axi_read(32'h18, rx_low);
axi_read(32'h1C, rx_high);

received_data = {rx_high, rx_low};

$display("RX LOW  = 0x%08h", rx_low);
$display("RX HIGH = 0x%08h", rx_high);
$display("RX DATA = 0x%016h", received_data);

if (received_data !== 64'hAAAAAAAAAAAAAAAA)
            $fatal(1, "FAIL: RX data mismatch");

        $display("PASS: RX FIFO data verified");

// ----------------------------------------------
        // FINAL RESULT
        // ----------------------------------------------

$display("--------------------------------");
        $display("ALL TESTS PASSED");
        $display("--------------------------------");

#100;
        $display("[%0t] DEBUG: Reached $finish at location 1", $time);
$finish;

    end

// --------------------------------------------------
    // 9. SIMULATION TIMEOUT
    // --------------------------------------------------

initial begin
        #200000;

$fatal(1, "ERROR: Simulation timeout");
    end

endmodule

