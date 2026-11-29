// Combinational test patterns for 640x480.
//   0 colour bars    1 grid    2 gradient    3 bus_addr as 16 big bits

module test_pattern (
    input  wire [1:0]  pattern,
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire [15:0] bus_addr,
    output reg  [7:0]  red,
    output reg  [7:0]  green,
    output reg  [7:0]  blue
);

    // Colour bars: 8 bars of 80 pixels; bar index bits are {r, g, b}.
    wire [2:0] bar_index;
    assign bar_index = (x < 80)  ? 3'd7 : (x < 160) ? 3'd6 : (x < 240) ? 3'd5 :
                       (x < 320) ? 3'd4 : (x < 400) ? 3'd3 : (x < 480) ? 3'd2 :
                       (x < 560) ? 3'd1 : 3'd0;

    // Bus pattern: 16 cells of 40 pixels, MSB on the left, rows 200..279.
    wire [3:0] bit_index = 4'd15 - x[9:0] / 40;
    wire       in_bits   = (y >= 200) && (y < 280) && (x < 640) && (x % 40 >= 4) && (x % 40 < 36);
    wire       bit_on    = bus_addr[bit_index];

    always @(*) begin
        case (pattern)
            2'd0: begin
                red   = bar_index[2] ? 8'hff : 8'h00;
                green = bar_index[1] ? 8'hff : 8'h00;
                blue  = bar_index[0] ? 8'hff : 8'h00;
            end
            2'd1: begin
                red   = (x[4:0] == 0 || y[4:0] == 0 || x == 639 || y == 479) ? 8'hff : 8'h00;
                green = red;
                blue  = red;
            end
            2'd2: begin
                red   = x[9:2];
                green = y[8:1];
                blue  = 8'hff - x[9:2];
            end
            default: begin
                red   = 8'h10;
                green = in_bits ? (bit_on ? 8'hff : 8'h30) : 8'h10;
                blue  = 8'h10;
            end
        endcase
    end

endmodule
