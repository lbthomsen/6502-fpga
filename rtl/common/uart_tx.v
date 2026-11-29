// 8N1 UART transmitter. Load a byte with send while ready is high.

module uart_tx #(
    parameter integer CLK_HZ = 12_000_000,
    parameter integer BAUD   = 115_200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] data,
    input  wire       send,
    output wire       ready,
    output reg        tx = 1'b1
);

    localparam integer DIVISOR = CLK_HZ / BAUD;
    localparam integer DIV_W   = $clog2(DIVISOR + 1);

    reg [DIV_W-1:0] div_count = 0;
    reg [3:0]       bit_count = 4'd0;      // 0 = idle, else bits left (10..1)
    reg [8:0]       shift     = 9'h1ff;

    assign ready = (bit_count == 4'd0);

    always @(posedge clk) begin
        if (rst) begin
            tx        <= 1'b1;
            bit_count <= 4'd0;
            div_count <= 0;
        end else if (bit_count == 4'd0) begin
            if (send) begin
                tx        <= 1'b0;                 // start bit
                shift     <= {1'b1, data};         // data LSB first, then stop bit
                bit_count <= 4'd10;
                div_count <= 0;
            end
        end else if (div_count == DIVISOR - 1) begin
            div_count <= 0;
            bit_count <= bit_count - 1'b1;
            tx        <= shift[0];
            shift     <= {1'b1, shift[8:1]};
            if (bit_count == 4'd1) tx <= 1'b1;
        end else begin
            div_count <= div_count + 1'b1;
        end
    end

endmodule
