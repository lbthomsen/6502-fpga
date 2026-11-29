// Checks the TMDS encoder: every data word decodes back to the input, control
// periods give the four DVI control codes, and running disparity stays bounded.

`timescale 1ns/1ps

module tb_tmds_encoder;

    reg        clk = 1'b0;
    reg  [7:0] data = 8'd0;
    reg  [1:0] ctrl = 2'b00;
    reg        de   = 1'b0;
    wire [9:0] tmds;

    tmds_encoder dut (.clk(clk), .data(data), .ctrl(ctrl), .de(de), .tmds(tmds));

    always #5 clk = !clk;

    function [7:0] decode(input [9:0] word);
        reg [7:0] d;
        integer i;
        begin
            d = word[9] ? ~word[7:0] : word[7:0];
            decode[0] = d[0];
            for (i = 1; i < 8; i = i + 1)
                decode[i] = word[8] ? (d[i] ^ d[i-1]) : ~(d[i] ^ d[i-1]);
        end
    endfunction

    function integer ones10(input [9:0] w);
        integer i;
        begin
            ones10 = 0;
            for (i = 0; i < 10; i = i + 1) ones10 = ones10 + w[i];
        end
    endfunction

    integer errors = 0;
    integer n;
    integer running_disparity = 0;
    integer max_disparity = 0;
    reg [7:0] expected;
    reg [9:0] expected_ctrl;

    initial begin
        // Control codes.
        for (n = 0; n < 4; n = n + 1) begin
            @(negedge clk);
            de = 1'b0; ctrl = n[1:0];
            @(posedge clk); #1;
            case (n)
                0: expected_ctrl = 10'b1101010100;
                1: expected_ctrl = 10'b0010101011;
                2: expected_ctrl = 10'b0101010100;
                default: expected_ctrl = 10'b1010101011;
            endcase
            if (tmds !== expected_ctrl) begin
                $display("FAIL ctrl %0d: got %b", n, tmds);
                errors = errors + 1;
            end
        end

        // Data words: all 256 values in order, then random.
        for (n = 0; n < 256 + 20000; n = n + 1) begin
            @(negedge clk);
            de   = 1'b1;
            data = (n < 256) ? n[7:0] : $random;
            expected = data;
            @(posedge clk); #1;
            if (decode(tmds) !== expected) begin
                $display("FAIL data %02x: word %b decodes to %02x", expected, tmds, decode(tmds));
                errors = errors + 1;
            end
            running_disparity = running_disparity + 2 * ones10(tmds) - 10;
            if (running_disparity >  max_disparity) max_disparity =  running_disparity;
            if (-running_disparity > max_disparity) max_disparity = -running_disparity;
        end

        if (max_disparity > 20) begin
            $display("FAIL running disparity reached %0d", max_disparity);
            errors = errors + 1;
        end

        if (errors == 0) $display("PASS tb_tmds_encoder (max disparity %0d)", max_disparity);
        else             $display("FAIL tb_tmds_encoder: %0d errors", errors);
        $finish;
    end

endmodule
