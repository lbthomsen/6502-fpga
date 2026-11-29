// Board bring-up for the Colorlight i5: exercises the clock controller, the
// LED/button boards and HDMI before the CPU exists. A counter stands in for
// the CPU bus: it advances once per cpu_ce, and every 4th "cycle" asserts
// sync, so instruction stepping can be tried.
//
// Buttons (btn board on pmodi):
//   0 run / stop          4 faster
//   1 step one cycle      5 reset bus counter
//   2 step "instruction"  6 next test pattern
//   3 slower              7 (unused)
//
// Status LEDs (pmodg):
//   0 sync   1 rw   2 cpu_ce (stretched)   3 running   4..6 speed   7 heartbeat

module bringup_top #(
    parameter integer DEBOUNCE_MS = 10     // shortened in simulation
) (
    input  wire       clk_25,
    output wire       led_n,
    output wire [7:0] led_addr_hi,
    output wire [7:0] led_addr_lo,
    output wire [7:0] led_data,
    output wire [7:0] led_status,
    input  wire [7:0] btn,
    output wire [3:0] gpdi_dp,
    output wire       uart_tx,
    input  wire       uart_rx
);

    localparam integer CLK_HZ = 25_000_000;

    // -----------------------------------------------------------------------
    // Clocks and reset
    // -----------------------------------------------------------------------
    wire clk_bit, clk, pll_locked;

    pll_25 pll (
        .clk_in  (clk_25),
        .clk_125 (clk_bit),
        .clk_25  (clk),
        .locked  (pll_locked)
    );

    reg [3:0] rst_count = 4'd0;
    wire      rst       = !rst_count[3];
    always @(posedge clk) begin
        if (!pll_locked)  rst_count <= 4'd0;
        else if (rst)     rst_count <= rst_count + 1'b1;
    end

    // -----------------------------------------------------------------------
    // Buttons
    // -----------------------------------------------------------------------
    wire [7:0] btn_level, btn_pressed;

    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : gen_btn
            debounce #(.CLK_HZ(CLK_HZ), .STABLE_MS(DEBOUNCE_MS)) db (
                .clk     (clk),
                .in_raw  (btn[i]),
                .level   (btn_level[i]),
                .pressed (btn_pressed[i])
            );
        end
    endgenerate

    // -----------------------------------------------------------------------
    // Clock control with a fake 1 MHz machine
    // -----------------------------------------------------------------------
    reg [4:0] machine_div = 5'd0;
    reg       machine_ce  = 1'b0;
    always @(posedge clk) begin
        machine_ce  <= (machine_div == 5'd24);
        machine_div <= (machine_div == 5'd24) ? 5'd0 : machine_div + 1'b1;
    end

    wire       cpu_ce, running;
    wire [2:0] speed_sel;
    reg [15:0] bus_addr = 16'd0;
    wire       bus_sync = (bus_addr[1:0] == 2'b00);
    wire       bus_rw   = !bus_addr[2];
    wire [7:0] bus_data = bus_addr[7:0] ^ bus_addr[15:8];

    clock_control #(.CLK_HZ(CLK_HZ)) clock_ctl (
        .clk        (clk),
        .rst        (rst),
        .machine_ce (machine_ce),
        .sync       (bus_sync),
        .run_toggle (btn_pressed[0]),
        .step_cycle (btn_pressed[1]),
        .step_instr (btn_pressed[2]),
        .speed_down (btn_pressed[3]),
        .speed_up   (btn_pressed[4]),
        .cpu_ce     (cpu_ce),
        .running    (running),
        .speed_sel  (speed_sel)
    );

    always @(posedge clk) begin
        if (rst || btn_pressed[5]) bus_addr <= 16'd0;
        else if (cpu_ce)           bus_addr <= bus_addr + 1'b1;
    end

    // Stretch cpu_ce so a single pulse is visible (~40 ms).
    reg [19:0] ce_stretch = 20'd0;
    always @(posedge clk) begin
        if (cpu_ce)                ce_stretch <= 20'hfffff;
        else if (ce_stretch != 0)  ce_stretch <= ce_stretch - 1'b1;
    end

    reg [24:0] heartbeat = 25'd0;
    always @(posedge clk) heartbeat <= heartbeat + 1'b1;

    assign led_addr_hi = bus_addr[15:8];
    assign led_addr_lo = bus_addr[7:0];
    assign led_data    = bus_data;
    assign led_status  = {heartbeat[24], speed_sel, running, ce_stretch != 0, bus_rw, bus_sync};
    assign led_n       = !heartbeat[24];

    // UART loopback for now.
    assign uart_tx = uart_rx;

    // -----------------------------------------------------------------------
    // Video test pattern
    // -----------------------------------------------------------------------
    wire [11:0] x, y;
    wire        de, hsync, vsync, frame_start;

    video_timing timing (
        .clk         (clk),
        .rst         (rst),
        .x           (x),
        .y           (y),
        .de          (de),
        .hsync       (hsync),
        .vsync       (vsync),
        .frame_start (frame_start)
    );

    reg [1:0] pattern = 2'd0;
    always @(posedge clk) if (btn_pressed[6]) pattern <= pattern + 1'b1;

    wire [7:0] test_red, test_green, test_blue;

    test_pattern patterns (
        .pattern  (pattern),
        .x        (x),
        .y        (y),
        .bus_addr (bus_addr),
        .red      (test_red),
        .green    (test_green),
        .blue     (test_blue)
    );

    // Register colour so it lines up with the (registered) timing signals.
    reg [7:0] red = 8'd0, green = 8'd0, blue = 8'd0;
    reg       de_d = 1'b0, hsync_d = 1'b1, vsync_d = 1'b1;
    always @(posedge clk) begin
        red     <= test_red;
        green   <= test_green;
        blue    <= test_blue;
        de_d    <= de;
        hsync_d <= hsync;
        vsync_d <= vsync;
    end

    dvi_out dvi (
        .clk_pixel (clk),
        .clk_bit   (clk_bit),
        .rst       (rst),
        .red       (red),
        .green     (green),
        .blue      (blue),
        .de        (de_d),
        .hsync     (hsync_d),
        .vsync     (vsync_d),
        .tmds_out  (gpdi_dp)
    );

endmodule
