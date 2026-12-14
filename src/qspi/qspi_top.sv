 
`timescale 1ns/1ps

module qspi_top #(
    parameter integer FIFO_DEPTH = 4,
    parameter integer DUMMY_CYCLES = 2,
    parameter integer CLKS_PER_SCLK_HALF = 1
)(
    input  logic clk,
    input  logic rst_n,

    // AXI4-Lite write interface
    input  logic [31:0] s_axi_awaddr,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,

    // AXI4-Lite read interface
    input  logic [31:0] s_axi_araddr,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // QSPI Flash interface
    output logic        qspi_cs_n,
    output logic        qspi_sclk,
    inout  wire  [3:0]  qspi_io,

    output logic irq
);

    // --------------------------------------------------
    // 1. REGISTER MAP
    // --------------------------------------------------

    localparam [31:0] REG_CTRL      = 32'h00;
    localparam [31:0] REG_CMD       = 32'h04;
    localparam [31:0] REG_ADDR_LO   = 32'h08;
    localparam [31:0] REG_ADDR_HI   = 32'h0C;
    localparam [31:0] REG_TX_LO     = 32'h10;
    localparam [31:0] REG_TX_HI     = 32'h14;
    localparam [31:0] REG_RX_LO     = 32'h18;
    localparam [31:0] REG_RX_HI     = 32'h1C;
    localparam [31:0] REG_STATUS    = 32'h20;
    localparam [31:0] REG_IRQ_EN    = 32'h24;
    localparam [31:0] REG_IRQ_STAT  = 32'h28;
    localparam [31:0] REG_DUMMY     = 32'h2C;

    // CTRL[0] = START (self-clearing)
    // CTRL[1] = 1: WRITE, 0: READ

    // STATUS:
    // bit 7 = RX not empty
    // bit 6 = TX full
    // bit 5 = RX full
    // bit 4 = TX empty
    // bit 3 = DONE
    // bit 2 = BUSY

    // --------------------------------------------------
    // 2. REGISTER STORAGE
    // --------------------------------------------------

    logic [31:0] ctrl_reg;
    logic [31:0] cmd_reg;
    logic [31:0] addr_lo_reg, addr_hi_reg;
    logic [31:0] tx_lo_reg, tx_hi_reg;
    logic [31:0] irq_enable_reg, irq_status_reg;
    logic [7:0]  dummy_reg;

    logic [63:0] rx_read_latch;

    logic aw_seen, w_seen;
    logic [31:0] awaddr_hold, wdata_hold;
    logic [3:0] wstrb_hold;

    logic [31:0] read_mux;

    function automatic [31:0] apply_wstrb(
        input [31:0] old_value,
        input [31:0] new_value,
        input [3:0]  strobe
    );
        integer k;
        begin
            apply_wstrb = old_value;
            for (k = 0; k < 4; k = k + 1)
                if (strobe[k])
                    apply_wstrb[k*8 +: 8] =
                        new_value[k*8 +: 8];
        end
    endfunction

    assign s_axi_awready = !aw_seen && !s_axi_bvalid;
    assign s_axi_wready  = !w_seen && !s_axi_bvalid;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_arready = !s_axi_rvalid;
    assign s_axi_rresp   = 2'b00;

    wire write_commit =
        aw_seen && w_seen && !s_axi_bvalid;

    wire start_request =
        write_commit &&
        (awaddr_hold == REG_CTRL) &&
        wdata_hold[0] &&
        wstrb_hold[0];

    // --------------------------------------------------
    // 3. FIFO INTERFACE
    // --------------------------------------------------

    logic [63:0] tx_mem [0:FIFO_DEPTH-1];
    logic [63:0] rx_mem [0:FIFO_DEPTH-1];

    integer tx_wr_ptr, tx_rd_ptr;
    integer rx_wr_ptr, rx_rd_ptr;
    integer tx_count, rx_count;

    logic tx_push, tx_pop;
    logic rx_push, rx_pop;

    logic [63:0] tx_push_data;
    logic [63:0] rx_push_data;

    wire [63:0] tx_fifo_head =
        (tx_count > 0) ? tx_mem[tx_rd_ptr] : 64'b0;

    wire [63:0] rx_fifo_head =
        (rx_count > 0) ? rx_mem[rx_rd_ptr] : 64'b0;

    wire tx_empty = (tx_count == 0);
    wire tx_full  = (tx_count == FIFO_DEPTH);
    wire rx_empty = (rx_count == 0);
    wire rx_full  = (rx_count == FIFO_DEPTH);

    // --------------------------------------------------
    // 4. FSM SIGNALS
    // --------------------------------------------------

    typedef enum logic [2:0] {
        ST_IDLE,
        ST_CMD,
        ST_ADDR,
        ST_DUMMY,
        ST_DATA,
        ST_FINISH
    } state_t;

    state_t state;

    logic [7:0]  cmd_shift;
    logic [63:0] addr_shift;
    logic [63:0] tx_shift;
    logic [63:0] rx_shift;

    logic [4:0] phase_count;
    logic [7:0] dummy_count;

    logic write_latched;
    logic done_sticky;
    logic done_pulse;
    logic busy;

    logic [3:0] io_out;
    logic io_oe;
    wire [3:0] io_in;

    assign qspi_io = io_oe ? io_out : 4'bzzzz;
    assign io_in = qspi_io;

    // --------------------------------------------------
    // 5. CLOCK DIVIDER
    // --------------------------------------------------

    localparam integer DIV_W =
        (CLKS_PER_SCLK_HALF <= 1) ? 1 :
        $clog2(CLKS_PER_SCLK_HALF);

    logic [DIV_W-1:0] div_count;

    wire clock_tick =
        (div_count == CLKS_PER_SCLK_HALF-1);

    wire sclk_rise_tick =
        clock_tick && !qspi_sclk &&
        (state != ST_IDLE) &&
        (state != ST_FINISH);

    wire sclk_fall_tick =
        clock_tick && qspi_sclk &&
        (state != ST_IDLE) &&
        (state != ST_FINISH);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_count <= '0;
            qspi_sclk <= 1'b0;
        end
        else if (state == ST_IDLE || state == ST_FINISH) begin
            div_count <= '0;
            qspi_sclk <= 1'b0;
        end
        else if (clock_tick) begin
            div_count <= '0;
            qspi_sclk <= ~qspi_sclk;
        end
        else begin
            div_count <= div_count + 1'b1;
        end
    end

    // --------------------------------------------------
    // 6. AXI REGISTER BLOCK
    // --------------------------------------------------

    always_comb begin
        read_mux = 32'h0;

        case (s_axi_araddr)
            REG_CTRL:
                read_mux = ctrl_reg;

            REG_CMD:
                read_mux = cmd_reg;

            REG_ADDR_LO:
                read_mux = addr_lo_reg;

            REG_ADDR_HI:
                read_mux = addr_hi_reg;

            REG_TX_LO:
                read_mux = tx_lo_reg;

            REG_TX_HI:
                read_mux = tx_hi_reg;

            REG_RX_LO:
                read_mux = rx_fifo_head[31:0];

            REG_RX_HI:
                read_mux = rx_read_latch[63:32];

            REG_STATUS:
                read_mux = {
                    24'b0,
                    !rx_empty,
                    tx_full,
                    rx_full,
                    tx_empty,
                    done_sticky,
                    busy,
                    2'b00
                };

            REG_IRQ_EN:
                read_mux = irq_enable_reg;

            REG_IRQ_STAT:
                read_mux = irq_status_reg;

            REG_DUMMY:
                read_mux = {24'b0, dummy_reg};

            default:
                read_mux = 32'h0;
        endcase
    end

    // FIFO requests are generated from the accepted AXI
    // transaction and the FSM completion event.

    always_comb begin
        tx_push = 1'b0;
        tx_pop = 1'b0;
        rx_pop = 1'b0;

        tx_push_data = {wdata_hold, tx_lo_reg};

        if (write_commit &&
            awaddr_hold == REG_TX_HI &&
            !tx_full)
            tx_push = 1'b1;

        if (start_request &&
            wdata_hold[1] &&
            !tx_empty)
            tx_pop = 1'b1;

        if (s_axi_arvalid &&
            s_axi_arready &&
            s_axi_araddr == REG_RX_LO &&
            !rx_empty)
            rx_pop = 1'b1;
    end

    // --------------------------------------------------
    // 7. TX/RX FIFO STORAGE
    // FIFO pointers, memory and counts are owned here.
    // --------------------------------------------------

    integer i;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_wr_ptr <= 0;
            tx_rd_ptr <= 0;
            rx_wr_ptr <= 0;
            rx_rd_ptr <= 0;
            tx_count <= 0;
            rx_count <= 0;

            for (i = 0; i < FIFO_DEPTH; i = i + 1) begin
                tx_mem[i] <= 64'b0;
                rx_mem[i] <= 64'b0;
            end
        end
        else begin

            // TX FIFO
            case ({tx_push, tx_pop})
                2'b10: begin
                    tx_mem[tx_wr_ptr] <= tx_push_data;
                    tx_wr_ptr <= (tx_wr_ptr == FIFO_DEPTH-1) ?
                                 0 : tx_wr_ptr + 1;
                    tx_count <= tx_count + 1;
                end

                2'b01: begin
                    tx_rd_ptr <= (tx_rd_ptr == FIFO_DEPTH-1) ?
                                 0 : tx_rd_ptr + 1;
                    tx_count <= tx_count - 1;
                end

                2'b11: begin
                    tx_mem[tx_wr_ptr] <= tx_push_data;
                    tx_wr_ptr <= (tx_wr_ptr == FIFO_DEPTH-1) ?
                                 0 : tx_wr_ptr + 1;

                    tx_rd_ptr <= (tx_rd_ptr == FIFO_DEPTH-1) ?
                                 0 : tx_rd_ptr + 1;
                end

                default: ;
            endcase

            // RX FIFO
            case ({rx_push, rx_pop})
                2'b10: begin
                    if (!rx_full) begin
                        rx_mem[rx_wr_ptr] <= rx_push_data;
                        rx_wr_ptr <= (rx_wr_ptr == FIFO_DEPTH-1) ?
                                     0 : rx_wr_ptr + 1;
                        rx_count <= rx_count + 1;
                    end
                end

                2'b01: begin
                    rx_rd_ptr <= (rx_rd_ptr == FIFO_DEPTH-1) ?
                                 0 : rx_rd_ptr + 1;
                    rx_count <= rx_count - 1;
                end

                2'b11: begin
                    rx_mem[rx_wr_ptr] <= rx_push_data;
                    rx_wr_ptr <= (rx_wr_ptr == FIFO_DEPTH-1) ?
                                 0 : rx_wr_ptr + 1;

                    rx_rd_ptr <= (rx_rd_ptr == FIFO_DEPTH-1) ?
                                 0 : rx_rd_ptr + 1;
                end

                default: ;
            endcase
        end
    end

    // --------------------------------------------------
    // 8. AXI REGISTER WRITE/READ SEQUENCING
    // Register storage is owned by this process.
    // --------------------------------------------------

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_seen <= 1'b0;
            w_seen <= 1'b0;

            awaddr_hold <= '0;
            wdata_hold <= '0;
            wstrb_hold <= '0;

            s_axi_bvalid <= 1'b0;
            s_axi_rvalid <= 1'b0;
            s_axi_rdata <= '0;

            ctrl_reg <= '0;
            cmd_reg <= 32'h000000EB;

            addr_lo_reg <= '0;
            addr_hi_reg <= '0;
            tx_lo_reg <= '0;
            tx_hi_reg <= '0;

            irq_enable_reg <= '0;
            irq_status_reg <= '0;

            dummy_reg <= DUMMY_CYCLES;
            rx_read_latch <= '0;
        end
        else begin

            if (s_axi_awvalid && s_axi_awready) begin
                aw_seen <= 1'b1;
                awaddr_hold <= s_axi_awaddr;
            end

            if (s_axi_wvalid && s_axi_wready) begin
                w_seen <= 1'b1;
                wdata_hold <= s_axi_wdata;
                wstrb_hold <= s_axi_wstrb;
            end

            if (write_commit) begin

                case (awaddr_hold)

                    REG_CTRL:
                        ctrl_reg <=
                            apply_wstrb(ctrl_reg, wdata_hold,
                                        wstrb_hold) & 32'hFFFFFFFE;

                    REG_CMD:
                        cmd_reg <=
                            apply_wstrb(cmd_reg, wdata_hold,
                                        wstrb_hold);

                    REG_ADDR_LO:
                        addr_lo_reg <=
                            apply_wstrb(addr_lo_reg, wdata_hold,
                                        wstrb_hold);

                    REG_ADDR_HI:
                        addr_hi_reg <=
                            apply_wstrb(addr_hi_reg, wdata_hold,
                                        wstrb_hold);

                    REG_TX_LO:
                        tx_lo_reg <=
                            apply_wstrb(tx_lo_reg, wdata_hold,
                                        wstrb_hold);

                    REG_TX_HI:
                        tx_hi_reg <=
                            apply_wstrb(tx_hi_reg, wdata_hold,
                                        wstrb_hold);

                    REG_IRQ_EN:
                        irq_enable_reg <=
                            apply_wstrb(irq_enable_reg, wdata_hold,
                                        wstrb_hold);

                    REG_IRQ_STAT:
                        irq_status_reg <=
                            irq_status_reg & ~wdata_hold;

                    REG_DUMMY:
                        dummy_reg <= apply_wstrb(
                            {24'b0,dummy_reg},
                            wdata_hold,
                            wstrb_hold
                        );

                    default: ;
                endcase

                aw_seen <= 1'b0;
                w_seen <= 1'b0;
                s_axi_bvalid <= 1'b1;
            end

            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;

            if (s_axi_arvalid && s_axi_arready) begin
                s_axi_rdata <= read_mux;
                s_axi_rvalid <= 1'b1;

                if (s_axi_araddr == REG_RX_LO && !rx_empty)
                    rx_read_latch <= rx_fifo_head;
            end

            if (s_axi_rvalid && s_axi_rready)
                s_axi_rvalid <= 1'b0;

            if (done_pulse)
                irq_status_reg[0] <= 1'b1;
        end
    end

    assign irq = |(irq_status_reg & irq_enable_reg);

    // --------------------------------------------------
    // 9. BUSY AND CHIP SELECT
    // --------------------------------------------------

    assign busy = (state != ST_IDLE);
    assign qspi_cs_n = (state == ST_IDLE ||
                        state == ST_FINISH);

    // --------------------------------------------------
    // 10. QSPI FINITE STATE MACHINE
    // --------------------------------------------------

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;

            cmd_shift <= '0;
            addr_shift <= '0;
            tx_shift <= '0;
            rx_shift <= '0;

            phase_count <= '0;
            dummy_count <= '0;

            write_latched <= 1'b0;

            io_out <= '0;
            io_oe <= 1'b0;

            done_sticky <= 1'b0;
            done_pulse <= 1'b0;
            rx_push <= 1'b0;
            rx_push_data <= '0;
        end
        else begin
            done_pulse <= 1'b0;
            rx_push <= 1'b0;

            case (state)

                // --------------------------------------
                ST_IDLE: begin
                    io_oe <= 1'b0;
                    phase_count <= '0;
                    dummy_count <= '0;

                    if (start_request &&
                        (!wdata_hold[1] || !tx_empty)) begin

                        cmd_shift <= cmd_reg[7:0];
                        addr_shift <= {addr_hi_reg,addr_lo_reg};

                        write_latched <= wdata_hold[1];

                        if (ctrl_reg[1])
                            tx_shift <= tx_fifo_head;
                        else
                            rx_shift <= '0;

                        done_sticky <= 1'b0;

                        // Load first command nibble before
                        // the first SCLK rising edge.
                        io_out <= cmd_reg[7:4];
                        io_oe <= 1'b1;

                        state <= ST_CMD;
                    end
                end

                // --------------------------------------
                ST_CMD: begin

                    // Sample/advance command on falling edge.
                    if (sclk_fall_tick) begin
                        cmd_shift <= {cmd_shift[3:0],4'b0};

                        if (phase_count == 1) begin
                            phase_count <= 0;

                            io_out <= addr_shift[63:60];
                            state <= ST_ADDR;
                        end
                        else begin
                            phase_count <= phase_count + 1'b1;
                            io_out <= cmd_shift[3:0];
                        end
                    end
                end

                // --------------------------------------
                ST_ADDR: begin
                    if (sclk_fall_tick) begin
                        addr_shift <= {addr_shift[59:0],4'b0};

                        if (phase_count == 15) begin
                            phase_count <= 0;
                            dummy_count <= 0;

                            if (write_latched) begin
                                io_out <= tx_shift[63:60];
                                io_oe <= 1'b1;
                                state <= ST_DATA;
                            end
                            else begin
                                io_oe <= 1'b0;

                                if (dummy_reg != 0)
                                    state <= ST_DUMMY;
                                else
                                    state <= ST_DATA;
                            end
                        end
                        else begin
                            phase_count <= phase_count + 1'b1;
                            io_out <= addr_shift[59:56];
                        end
                    end
                end

                // --------------------------------------
                ST_DUMMY: begin
                    if (sclk_rise_tick) begin
                        if (dummy_count + 1 >= dummy_reg) begin
                            dummy_count <= 0;
                            phase_count <= 0;
                            state <= ST_DATA;
                        end
                        else begin
                            dummy_count <= dummy_count + 1'b1;
                        end
                    end
                end

                // --------------------------------------
                ST_DATA: begin

                    if (write_latched) begin

                        if (sclk_fall_tick) begin
                            tx_shift <= {tx_shift[59:0],4'b0};

                            if (phase_count == 15) begin
                                phase_count <= 0;
                                state <= ST_FINISH;
                            end
                            else begin
                                phase_count <= phase_count + 1'b1;
                                io_out <= tx_shift[59:56];
                            end
                        end
                    end
                    else begin

                        if (sclk_rise_tick) begin
                            rx_shift <= {rx_shift[59:0],io_in};

                            if (phase_count == 15) begin
                                phase_count <= 0;
                                state <= ST_FINISH;
                            end
                            else begin
                                phase_count <= phase_count + 1'b1;
                            end
                        end
                    end
                end

                // --------------------------------------
                ST_FINISH: begin
                    io_oe <= 1'b0;
                    done_sticky <= 1'b1;
                    done_pulse <= 1'b1;

                    if (!write_latched) begin
                        rx_push <= 1'b1;
                        rx_push_data <= rx_shift;
                    end

                    state <= ST_IDLE;
                end

                default: begin
                    state <= ST_IDLE;
                    io_oe <= 1'b0;
                end

            endcase
        end
    end

endmodule
