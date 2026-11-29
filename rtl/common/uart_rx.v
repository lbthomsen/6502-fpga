// 8N1 UART receiver. valid pulses for one clock with the received byte.

module uart_rx #(
    parameter integer CLK_HZ = 12_000_000,
    parameter integer BAUD   = 115_200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       rx,
    output reg  [7:0] data  = 8'd0,
    output reg        valid = 1'b0
);

    localparam integer DIVISOR = CLK_HZ / BAUD;
    localparam integer DIV_W   = $clog2(DIVISOR + 1);

    reg [1:0]       rx_sync   = 2'b11;
    reg [DIV_W-1:0] div_count = 0;
    reg [3:0]       bit_count = 4'd0;      // 0 = idle
    reg [7:0]       shift     = 8'd0;

    wire rx_in = rx_sync[1];

    always @(posedge clk) begin
        rx_sync <= {rx_sync[0], rx};
        valid   <= 1'b0;

        if (rst) begin
            bit_count <= 4'd0;
        end else if (bit_count == 4'd0) begin
            if (!rx_in) begin
                // Start bit: sample again in its middle.
                bit_count <= 4'd10;
                div_count <= DIVISOR / 2;
            end
        end else if (div_count == DIVISOR - 1) begin
            div_count <= 0;
            bit_count <= bit_count - 1'b1;
            case (bit_count)
                4'd10: if (rx_in) bit_count <= 4'd0;          // false start
                4'd1:  begin                                   // stop bit
                    if (rx_in) begin
                        data  <= shift;
                        valid <= 1'b1;
                    end
                end
                default: shift <= {rx_in, shift[7:1]};
            endcase
        end else begin
            div_count <= div_count + 1'b1;
        end
    end

endmodule
