// DVI transmitter for ECP5: three TMDS encoders plus 10:1 serialisers built
// from ODDRX1F at clk_bit (5x pixel clock, DDR -> 10 bits per pixel).
// clk_pixel and clk_bit must come from the same PLL.
//
// tmds_out[0..2] = data channels (blue, green, red), tmds_out[3] = clock.

module dvi_out (
    input  wire       clk_pixel,
    input  wire       clk_bit,
    input  wire       rst,
    input  wire [7:0] red,
    input  wire [7:0] green,
    input  wire [7:0] blue,
    input  wire       de,
    input  wire       hsync,
    input  wire       vsync,
    output wire [3:0] tmds_out
);

    wire [9:0] tmds_blue, tmds_green, tmds_red;

    tmds_encoder enc_blue  (.clk(clk_pixel), .data(blue),  .ctrl({vsync, hsync}), .de(de), .tmds(tmds_blue));
    tmds_encoder enc_green (.clk(clk_pixel), .data(green), .ctrl(2'b00),          .de(de), .tmds(tmds_green));
    tmds_encoder enc_red   (.clk(clk_pixel), .data(red),   .ctrl(2'b00),          .de(de), .tmds(tmds_red));

    // Reload the shift registers every 5 bit-clocks. The pixel-domain words
    // are stable for a whole pixel period, so sampling them here is safe.
    reg [2:0] load_count = 3'd0;
    reg [9:0] shift_blue = 10'd0, shift_green = 10'd0, shift_red = 10'd0, shift_clk = 10'd0;

    always @(posedge clk_bit) begin
        if (load_count == 3'd4) begin
            load_count  <= 3'd0;
            shift_blue  <= tmds_blue;
            shift_green <= tmds_green;
            shift_red   <= tmds_red;
            shift_clk   <= 10'b0000011111;
        end else begin
            load_count  <= load_count + 1'b1;
            shift_blue  <= {2'b00, shift_blue[9:2]};
            shift_green <= {2'b00, shift_green[9:2]};
            shift_red   <= {2'b00, shift_red[9:2]};
            shift_clk   <= {2'b00, shift_clk[9:2]};
        end
    end

    ODDRX1F ddr_blue  (.SCLK(clk_bit), .RST(1'b0), .D0(shift_blue[0]),  .D1(shift_blue[1]),  .Q(tmds_out[0]));
    ODDRX1F ddr_green (.SCLK(clk_bit), .RST(1'b0), .D0(shift_green[0]), .D1(shift_green[1]), .Q(tmds_out[1]));
    ODDRX1F ddr_red   (.SCLK(clk_bit), .RST(1'b0), .D0(shift_red[0]),   .D1(shift_red[1]),   .Q(tmds_out[2]));
    ODDRX1F ddr_clk   (.SCLK(clk_bit), .RST(1'b0), .D0(shift_clk[0]),   .D1(shift_clk[1]),   .Q(tmds_out[3]));

endmodule
