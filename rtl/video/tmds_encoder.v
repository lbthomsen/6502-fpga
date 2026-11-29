// DVI 1.0 TMDS 8b/10b encoder (one channel). Output bit 0 is sent first.

module tmds_encoder (
    input  wire       clk,
    input  wire [7:0] data,
    input  wire [1:0] ctrl,     // {c1, c0}, sent while de is low
    input  wire       de,
    output reg  [9:0] tmds = 10'd0
);

    function [3:0] count_ones(input [7:0] v);
        integer i;
        begin
            count_ones = 4'd0;
            for (i = 0; i < 8; i = i + 1)
                count_ones = count_ones + v[i];
        end
    endfunction

    // Stage 1: transition minimisation.
    wire [3:0] data_ones = count_ones(data);
    wire       use_xnor  = (data_ones > 4'd4) || (data_ones == 4'd4 && data[0] == 1'b0);

    wire [8:0] q_m;
    assign q_m[0] = data[0];
    genvar g;
    generate
        for (g = 1; g < 8; g = g + 1) begin : gen_q_m
            assign q_m[g] = use_xnor ? ~(q_m[g-1] ^ data[g]) : (q_m[g-1] ^ data[g]);
        end
    endgenerate
    assign q_m[8] = ~use_xnor;

    // Stage 2: DC balance. balance = ones - zeros of q_m[7:0], range -8..8.
    wire        [3:0] q_m_ones = count_ones(q_m[7:0]);
    wire signed [5:0] balance  = $signed({1'b0, q_m_ones, 1'b0}) - 6'sd8;
    wire signed [5:0] q_m8_x2  = q_m[8]  ? 6'sd2 : 6'sd0;
    wire signed [5:0] nq_m8_x2 = q_m[8]  ? 6'sd0 : 6'sd2;

    reg signed [5:0] disparity = 6'sd0;

    always @(posedge clk) begin
        if (!de) begin
            disparity <= 6'sd0;
            case (ctrl)
                2'b00: tmds <= 10'b1101010100;
                2'b01: tmds <= 10'b0010101011;
                2'b10: tmds <= 10'b0101010100;
                2'b11: tmds <= 10'b1010101011;
            endcase
        end else if (disparity == 0 || balance == 0) begin
            tmds      <= {~q_m[8], q_m[8], q_m[8] ? q_m[7:0] : ~q_m[7:0]};
            disparity <= q_m[8] ? disparity + balance : disparity - balance;
        end else if ((disparity > 0 && balance > 0) || (disparity < 0 && balance < 0)) begin
            tmds      <= {1'b1, q_m[8], ~q_m[7:0]};
            disparity <= disparity + q_m8_x2 - balance;
        end else begin
            tmds      <= {1'b0, q_m[8], q_m[7:0]};
            disparity <= disparity - nq_m8_x2 + balance;
        end
    end

endmodule
