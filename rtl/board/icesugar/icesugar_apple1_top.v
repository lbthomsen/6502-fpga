// Apple-1 style machine on the iCESugar v1.5 (iCE40UP5K).
//
//   Terminal   iCELink USB serial, 115200 8N1 (Ctrl-R resets the CPU)
//   RAM        64 KB in two SPRAM blocks (byte lanes of 16-bit words)
//   RGB LED    green = running, red = stopped / stepping
//   PMOD2      LED board; DIP sw[1:0] selects what it shows:
//                0 address high   1 address low   2 data   3 status
//              status: 0 sync, 1 rw, 2 cpu_ce, 3 running, 4..6 speed
//   PMOD3      button board (optional; ignored when not fitted):
//                0 run/stop  1 step cycle  2 step instruction
//                3 slower    4 faster      5 reset

module icesugar_apple1_top (
    input  wire       clk_12,
    input  wire       uart_rx,
    output wire       uart_tx,
    output wire       led_r_n,
    output wire       led_g_n,
    output wire       led_b_n,
    input  wire [3:0] sw,
    output wire [7:0] led_board,
    input  wire [7:0] btn
);

    localparam integer CLK_HZ = 12_000_000;

    wire clk = clk_12;

    reg [3:0] por_count = 4'd0;
    wire      por       = !por_count[3];
    always @(posedge clk) if (por) por_count <= por_count + 1'b1;

    // -----------------------------------------------------------------------
    // Button board: the pins have pull-ups, and the board's 10k pull-downs
    // override them. All eight high for 100 ms means no board is fitted.
    // -----------------------------------------------------------------------
    reg [7:0]  btn_sync_0 = 8'hff, btn_sync = 8'hff;
    reg [20:0] all_high_count = 21'd0;
    reg        board_present = 1'b0;
    always @(posedge clk) begin
        btn_sync_0 <= btn;
        btn_sync   <= btn_sync_0;
        if (btn_sync != 8'hff) begin
            all_high_count <= 21'd0;
            board_present  <= 1'b1;
        end else if (all_high_count != 21'h1fffff) begin
            all_high_count <= all_high_count + 1'b1;
        end else begin
            board_present  <= 1'b0;
        end
    end

    wire [7:0] btn_pressed;
    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : gen_btn
            wire level, pressed;
            debounce #(.CLK_HZ(CLK_HZ)) db (
                .clk(clk), .in_raw(btn_sync[i] && board_present), .level(level), .pressed(pressed)
            );
            assign btn_pressed[i] = pressed;
        end
    endgenerate

    // -----------------------------------------------------------------------
    // Clock: 1 MHz machine, run-time speed control
    // -----------------------------------------------------------------------
    reg [3:0] machine_div = 4'd0;
    reg       machine_ce  = 1'b0;
    always @(posedge clk) begin
        machine_ce  <= (machine_div == 4'd11);
        machine_div <= (machine_div == 4'd11) ? 4'd0 : machine_div + 1'b1;
    end

    wire       cpu_ce, running;
    wire [2:0] speed_sel;
    wire [15:0] bus_addr;
    wire [7:0]  bus_data;
    wire        bus_rw, bus_sync;

    clock_control #(.CLK_HZ(CLK_HZ)) clock_ctl (
        .clk(clk), .rst(por), .machine_ce(machine_ce), .sync(bus_sync),
        .run_toggle(btn_pressed[0]), .step_cycle(btn_pressed[1]), .step_instr(btn_pressed[2]),
        .speed_down(btn_pressed[3]), .speed_up(btn_pressed[4]),
        .cpu_ce(cpu_ce), .running(running), .speed_sel(speed_sel)
    );

    // -----------------------------------------------------------------------
    // Machine
    // -----------------------------------------------------------------------
    wire [15:0] ram_addr;
    wire [7:0]  ram_wdata;
    wire        ram_we;
    wire [7:0]  ram_rdata;

    apple1 #(.CLK_HZ(CLK_HZ)) machine (
        .clk(clk), .rst(por || btn_pressed[5]), .cpu_ce(cpu_ce),
        .uart_rx(uart_rx), .uart_tx(uart_tx),
        .display_char(), .display_strobe(), .display_clear(), .display_busy(1'b0),
        .ram_addr(ram_addr), .ram_wdata(ram_wdata), .ram_we(ram_we), .ram_rdata(ram_rdata),
        .bus_addr(bus_addr), .bus_data(bus_data), .bus_rw(bus_rw), .bus_sync(bus_sync),
        .cpu_pc()
    );

    // -----------------------------------------------------------------------
    // 64 KB RAM: SPRAM bank = addr[15], word = addr[14:1], byte lane = addr[0].
    // -----------------------------------------------------------------------
    wire [15:0] spram_out [0:1];
    reg  [1:0]  read_sel = 2'd0;
    always @(posedge clk) read_sel <= {ram_addr[15], ram_addr[0]};

    generate
        for (i = 0; i < 2; i = i + 1) begin : gen_spram
            SB_SPRAM256KA spram (
                .ADDRESS    (ram_addr[14:1]),
                .DATAIN     ({ram_wdata, ram_wdata}),
                .MASKWREN   (ram_addr[0] ? 4'b1100 : 4'b0011),
                .WREN       (ram_we && ram_addr[15] == i),
                .CHIPSELECT (1'b1),
                .CLOCK      (clk),
                .STANDBY    (1'b0),
                .SLEEP      (1'b0),
                .POWEROFF   (1'b1),
                .DATAOUT    (spram_out[i])
            );
        end
    endgenerate

    wire [15:0] bank_out = spram_out[read_sel[1]];
    assign ram_rdata = read_sel[0] ? bank_out[15:8] : bank_out[7:0];

    // -----------------------------------------------------------------------
    // Lights
    // -----------------------------------------------------------------------
    reg [20:0] ce_stretch = 21'd0;
    always @(posedge clk) begin
        if (cpu_ce)               ce_stretch <= 21'h1fffff;
        else if (ce_stretch != 0) ce_stretch <= ce_stretch - 1'b1;
    end

    wire [7:0] status = {1'b0, speed_sel, running, ce_stretch != 0, bus_rw, bus_sync};

    assign led_board = (sw[1:0] == 2'd0) ? bus_addr[15:8] :
                       (sw[1:0] == 2'd1) ? bus_addr[7:0]  :
                       (sw[1:0] == 2'd2) ? bus_data       : status;

    assign led_g_n = !running;
    assign led_r_n = running;
    assign led_b_n = 1'b1;

endmodule
