// Synchronise and debounce one active-high input. Produces a clean level and a
// one-clock pulse on each press (rising edge of the debounced level).

module debounce #(
    parameter integer CLK_HZ    = 25_000_000,
    parameter integer STABLE_MS = 10
) (
    input  wire clk,
    input  wire in_raw,
    output reg  level   = 1'b0,
    output reg  pressed = 1'b0
);

    localparam integer COUNT_MAX = CLK_HZ / 1000 * STABLE_MS;
    localparam integer COUNT_W   = $clog2(COUNT_MAX + 1);

    reg [1:0]         sync_ff = 2'b00;
    reg [COUNT_W-1:0] count   = 0;

    always @(posedge clk) begin
        sync_ff <= {sync_ff[0], in_raw};
        pressed <= 1'b0;

        if (sync_ff[1] == level) begin
            count <= 0;
        end else if (count == COUNT_MAX[COUNT_W-1:0]) begin
            count   <= 0;
            level   <= sync_ff[1];
            pressed <= sync_ff[1];
        end else begin
            count <= count + 1'b1;
        end
    end

endmodule
