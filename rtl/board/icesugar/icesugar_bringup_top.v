// iCESugar v1.5 smoke test: checks clock, UART, RGB LED, DIP switch and the
// LED/button boards before the CPU goes on.
//
//   RGB LED   green blinks (heartbeat); red while any button is pressed
//   UART      prints a banner at start-up, then echoes every character
//             (115200 8N1 on the iCELink serial port)
//   LED board on PMOD2:
//             any button pressed -> shows the buttons
//             sw[0] on           -> walking bit, channel 0 -> 7 (1 step/s)
//             otherwise          -> last character received

module icesugar_bringup_top (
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

    reg [3:0] rst_count = 4'd0;
    wire      rst       = !rst_count[3];
    always @(posedge clk) if (rst) rst_count <= rst_count + 1'b1;

    // ---- Heartbeat and walking bit -----------------------------------------
    reg [23:0] second = 24'd0;
    reg        tick   = 1'b0;
    always @(posedge clk) begin
        tick   <= (second == CLK_HZ - 1);
        second <= (second == CLK_HZ - 1) ? 24'd0 : second + 1'b1;
    end

    reg [7:0] walking = 8'd1;
    always @(posedge clk) if (tick) walking <= {walking[6:0], walking[7]};

    // ---- Buttons (synchronised only; LEDs show the raw state) ----------------
    reg [7:0] btn_sync_0 = 8'd0, btn_sync = 8'd0;
    always @(posedge clk) begin
        btn_sync_0 <= btn;
        btn_sync   <= btn_sync_0;
    end

    // ---- UART: banner, then echo ---------------------------------------------
    wire [7:0] rx_data;
    wire       rx_valid;
    wire       tx_ready;
    reg  [7:0] tx_data = 8'd0;
    reg        tx_send = 1'b0;

    uart_rx #(.CLK_HZ(CLK_HZ)) rx_inst (
        .clk(clk), .rst(rst), .rx(uart_rx), .data(rx_data), .valid(rx_valid)
    );
    uart_tx #(.CLK_HZ(CLK_HZ)) tx_inst (
        .clk(clk), .rst(rst), .data(tx_data), .send(tx_send), .ready(tx_ready), .tx(uart_tx)
    );

    localparam [8*24-1:0] BANNER = "\r\n6502-fpga iCESugar ok\r\n";
    localparam integer    BANNER_LEN = 24;

    reg [4:0] banner_pos = 5'd0;
    reg [7:0] last_rx    = 8'h00;
    reg       echo_pending = 1'b0;

    always @(posedge clk) begin
        tx_send <= 1'b0;
        if (rx_valid) begin
            last_rx      <= rx_data;
            echo_pending <= 1'b1;
        end
        if (!rst && tx_ready && !tx_send) begin
            if (banner_pos < BANNER_LEN) begin
                tx_data    <= BANNER[8*(BANNER_LEN - 1 - banner_pos) +: 8];
                tx_send    <= 1'b1;
                banner_pos <= banner_pos + 1'b1;
            end else if (echo_pending) begin
                tx_data      <= last_rx;
                tx_send      <= 1'b1;
                echo_pending <= rx_valid;
            end
        end
    end

    // ---- Outputs ---------------------------------------------------------------
    assign led_board = (btn_sync != 8'd0) ? btn_sync :
                       sw[0]              ? walking  :
                                            last_rx;

    assign led_g_n = !second[23];
    assign led_r_n = !(btn_sync != 8'd0);
    assign led_b_n = 1'b1;

endmodule
