// VGA-style timing generator. Defaults: 640x480 @ 60 Hz (25 MHz pixel clock,
// close enough to 25.175 MHz for every monitor tried so far).
// Outputs are registered and aligned with each other.

module video_timing #(
    parameter integer H_ACTIVE = 640,
    parameter integer H_FRONT  = 16,
    parameter integer H_SYNC   = 96,
    parameter integer H_BACK   = 48,
    parameter integer V_ACTIVE = 480,
    parameter integer V_FRONT  = 10,
    parameter integer V_SYNC   = 2,
    parameter integer V_BACK   = 33,
    parameter         H_SYNC_POL = 1'b0,    // 0 = negative
    parameter         V_SYNC_POL = 1'b0
) (
    input  wire        clk,
    input  wire        rst,
    output reg  [11:0] x     = 12'd0,
    output reg  [11:0] y     = 12'd0,
    output reg         de    = 1'b0,
    output reg         hsync = 1'b0,
    output reg         vsync = 1'b0,
    output reg         frame_start = 1'b0     // one pulse at (0,0)
);

    localparam integer H_TOTAL = H_ACTIVE + H_FRONT + H_SYNC + H_BACK;
    localparam integer V_TOTAL = V_ACTIVE + V_FRONT + V_SYNC + V_BACK;

    reg [11:0] h_count = 12'd0;
    reg [11:0] v_count = 12'd0;

    always @(posedge clk) begin
        if (rst) begin
            h_count <= 12'd0;
            v_count <= 12'd0;
        end else if (h_count == H_TOTAL - 1) begin
            h_count <= 12'd0;
            v_count <= (v_count == V_TOTAL - 1) ? 12'd0 : v_count + 1'b1;
        end else begin
            h_count <= h_count + 1'b1;
        end

        x           <= h_count;
        y           <= v_count;
        de          <= !rst && (h_count < H_ACTIVE) && (v_count < V_ACTIVE);
        hsync       <= ((h_count >= H_ACTIVE + H_FRONT) &&
                        (h_count <  H_ACTIVE + H_FRONT + H_SYNC)) ? H_SYNC_POL : ~H_SYNC_POL;
        vsync       <= ((v_count >= V_ACTIVE + V_FRONT) &&
                        (v_count <  V_ACTIVE + V_FRONT + V_SYNC)) ? V_SYNC_POL : ~V_SYNC_POL;
        frame_start <= (h_count == 0) && (v_count == 0);
    end

endmodule
