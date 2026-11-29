// Apple-1 style machine: 6502, RAM, 8 KB ROM and an Apple-1 compatible PIA
// whose keyboard and display are a serial terminal.
//
// Memory map
//   $0000-$CFFF  RAM (provided by the board, synchronous read)
//   $D010-$D013  PIA: KBD, KBDCR, DSP, DSPCR (mirrored through $D0xx)
//   $E000-$FFFF  ROM: $E000 Integer BASIC (if built), $F800 monitor
//
// Terminal
//   Input is converted as an Apple-1 keyboard would: lower case to upper
//   case, backspace/delete to '_' (rubout), line feeds dropped.
//   Output: carriage return becomes CR LF.
//   Ctrl-R resets the CPU. Ctrl-L clears the screen (the Apple-1 CLEAR
//   SCREEN key) on boards with a display.
//
// Display: every character written to DSP also appears on display_char with
// a one-clock display_strobe. The CPU sees DSP busy while display_busy is high,
// so a board without a display ties it low.
//
// Timing: the CPU advances on cpu_ce. RAM, ROM and I/O reads are registered,
// so cpu_ce must be at least 2 clocks apart (always true at machine speed).

module apple1 #(
    parameter integer CLK_HZ   = 12_000_000,
    parameter integer BAUD     = 115_200,
    parameter         ROM_FILE = "build/firmware/apple1_rom.hex"
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        cpu_ce,

    input  wire        uart_rx,
    output wire        uart_tx,

    // Optional display (e.g. text_screen on HDMI).
    output wire [6:0]  display_char,
    output reg         display_strobe = 1'b0,
    output reg         display_clear  = 1'b0,
    input  wire        display_busy,

    // RAM: data must be valid one clock after ram_addr changes.
    output wire [15:0] ram_addr,
    output wire [7:0]  ram_wdata,
    output wire        ram_we,
    input  wire [7:0]  ram_rdata,

    // Bus view for LED boards and debugging.
    output wire [15:0] bus_addr,
    output wire [7:0]  bus_data,
    output wire        bus_rw,
    output wire        bus_sync,
    output wire [15:0] cpu_pc
);

    // -----------------------------------------------------------------------
    // CPU
    // -----------------------------------------------------------------------
    wire [15:0] addr;
    wire [7:0]  data_out;
    wire        rw, sync;
    reg  [7:0]  data_in;
    reg         cpu_rst = 1'b1;

    cpu_6502 cpu (
        .clk(clk), .rst(cpu_rst), .ce(cpu_ce),
        .addr(addr), .data_out(data_out), .rw(rw), .sync(sync), .data_in(data_in),
        .rdy(1'b1), .irq_n(1'b1), .nmi_n(1'b1),
        .load_state(1'b0), .load_pc(16'd0), .load_a(8'd0), .load_x(8'd0),
        .load_y(8'd0), .load_s(8'd0), .load_p(8'd0),
        .reg_pc(cpu_pc), .reg_a(), .reg_x(), .reg_y(), .reg_s(), .reg_p()
    );

    wire sel_rom = (addr[15:13] == 3'b111);
    wire sel_io  = (addr[15:8] == 8'hd0);
    wire sel_ram = !sel_rom && !(addr[15:12] == 4'hd);
    wire bus_cycle = cpu_ce && !cpu_rst;

    assign ram_addr  = addr;
    assign ram_wdata = data_out;
    assign ram_we    = bus_cycle && !rw && sel_ram;

    assign bus_addr = addr;
    assign bus_data = rw ? data_in : data_out;
    assign bus_rw   = rw;
    assign bus_sync = sync;

    // -----------------------------------------------------------------------
    // ROM
    // -----------------------------------------------------------------------
    reg [7:0] rom [0:8191];
    reg [7:0] rom_q = 8'd0;
    initial $readmemh(ROM_FILE, rom);
    always @(posedge clk) rom_q <= rom[addr[12:0]];

    // -----------------------------------------------------------------------
    // PIA and terminal
    // -----------------------------------------------------------------------
    wire [7:0] rx_data;
    wire       rx_valid;
    wire       tx_ready;
    reg  [7:0] tx_data = 8'd0;
    reg        tx_send = 1'b0;

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) rx_inst (
        .clk(clk), .rst(rst), .rx(uart_rx), .data(rx_data), .valid(rx_valid)
    );
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) tx_inst (
        .clk(clk), .rst(rst), .data(tx_data), .send(tx_send), .ready(tx_ready), .tx(uart_tx)
    );

    reg [6:0] kbd_data  = 7'd0;      // key presented at KBD
    reg       kbd_ready = 1'b0;

    // 256-key type-ahead buffer, so pasted text is not lost while the CPU
    // is busy. Synchronous read (block RAM).
    reg [6:0] kbd_fifo [0:255];
    reg [7:0] fifo_wr = 8'd0, fifo_rd = 8'd0;
    reg [6:0] fifo_q  = 7'd0;
    reg       fifo_fetch = 1'b0;
    wire      fifo_empty = (fifo_wr == fifo_rd);
    wire      fifo_full  = (fifo_wr + 8'd1 == fifo_rd);
    reg       fifo_push  = 1'b0;
    reg [6:0] fifo_in    = 7'd0;

    always @(posedge clk) begin
        if (fifo_push && !fifo_full) kbd_fifo[fifo_wr] <= fifo_in;
        fifo_q <= kbd_fifo[fifo_rd];
    end
    reg [7:0] kbd_cr    = 8'd0;
    reg [7:0] dsp_cr    = 8'd0;
    reg [6:0] dsp_char  = 7'd0;
    reg       dsp_pending = 1'b0;      // character waiting for the UART
    reg       lf_pending  = 1'b0;      // line feed after a carriage return
    reg       reset_request = 1'b0;

    wire dsp_busy = dsp_pending || lf_pending || !tx_ready || tx_send || display_busy || display_strobe;

    assign display_char = dsp_char;

    // Keyboard conversion.
    reg [6:0] key;
    always @(*) begin
        key = rx_data[6:0];
        if (key >= 7'h61 && key <= 7'h7a) key = key - 7'h20;        // a-z -> A-Z
        if (key == 7'h08 || key == 7'h7f) key = 7'h5f;               // rubout
    end

    reg [7:0] io_q = 8'd0;
    always @(posedge clk) begin
        case (addr[1:0])
            2'd0: io_q <= {1'b1, kbd_data};
            2'd1: io_q <= {kbd_ready, kbd_cr[6:0]};
            2'd2: io_q <= {dsp_busy, 7'd0};
            2'd3: io_q <= dsp_cr;
        endcase
    end

    always @(posedge clk) begin
        tx_send        <= 1'b0;
        reset_request  <= 1'b0;
        display_strobe <= 1'b0;
        display_clear  <= 1'b0;

        fifo_push <= 1'b0;

        if (rst || cpu_rst) begin
            // The PIA is reset with the CPU, as on the real board.
            kbd_ready   <= 1'b0;
            kbd_cr      <= 8'd0;
            dsp_cr      <= 8'd0;
            dsp_pending <= 1'b0;
            lf_pending  <= 1'b0;
            fifo_fetch  <= 1'b0;
            fifo_rd     <= fifo_wr;          // drop typed-ahead keys
        end else begin
            // Keyboard: received characters go into the FIFO.
            if (rx_valid) begin
                if (rx_data[6:0] == 7'h12) begin
                    reset_request <= 1'b1;                           // Ctrl-R
                end else if (rx_data[6:0] == 7'h0c) begin
                    display_clear <= 1'b1;                           // Ctrl-L
                end else if (rx_data[6:0] != 7'h0a) begin
                    fifo_in   <= key;
                    fifo_push <= 1'b1;
                end
            end
            if (fifo_push && !fifo_full) fifo_wr <= fifo_wr + 8'd1;

            // Present the next key at KBD when the previous one was read.
            if (fifo_fetch) begin
                kbd_data   <= fifo_q;
                kbd_ready  <= 1'b1;
                fifo_fetch <= 1'b0;
            end else if (!kbd_ready && !fifo_empty) begin
                fifo_fetch <= 1'b1;
                fifo_rd    <= fifo_rd + 8'd1;
            end

            // CPU accesses to the PIA.
            if (bus_cycle && sel_io) begin
                if (rw) begin
                    if (addr[1:0] == 2'd0) kbd_ready <= 1'b0;        // reading KBD clears the strobe
                end else begin
                    case (addr[1:0])
                        2'd1: kbd_cr <= data_out;
                        2'd2: if (dsp_cr[2] && !dsp_busy) begin      // data register (not DDR)
                            dsp_char       <= data_out[6:0];
                            dsp_pending    <= 1'b1;
                            display_strobe <= 1'b1;
                        end
                        2'd3: dsp_cr <= data_out;
                        default: ;
                    endcase
                end
            end

            // Display: send to the UART, CR becomes CR LF.
            if (tx_ready && !tx_send) begin
                if (dsp_pending) begin
                    tx_data     <= {1'b0, dsp_char};
                    tx_send     <= 1'b1;
                    dsp_pending <= 1'b0;
                    lf_pending  <= (dsp_char == 7'h0d);
                end else if (lf_pending) begin
                    tx_data    <= 8'h0a;
                    tx_send    <= 1'b1;
                    lf_pending <= 1'b0;
                end
            end
        end
    end

    // -----------------------------------------------------------------------
    // Read data and reset
    // -----------------------------------------------------------------------
    reg [1:0] src_q = 2'd0;
    always @(posedge clk) src_q <= sel_rom ? 2'd1 : sel_io ? 2'd2 : 2'd0;

    always @(*) begin
        case (src_q)
            2'd1:    data_in = rom_q;
            2'd2:    data_in = io_q;
            default: data_in = ram_rdata;
        endcase
    end

    reg [3:0] reset_count = 4'd0;
    always @(posedge clk) begin
        if (rst || reset_request) begin
            reset_count <= 4'd0;
            cpu_rst     <= 1'b1;
        end else if (reset_count != 4'd15) begin
            reset_count <= reset_count + 1'b1;
        end else begin
            cpu_rst <= 1'b0;
        end
    end

endmodule
