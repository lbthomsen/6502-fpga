// Simulation-only DVI receiver. Samples the four TMDS lines on both edges of
// the bit clock, word-aligns on the clock channel, decodes pixels and sync,
// rebuilds frames, and optionally writes each frame as a binary PPM.
//
// Frame geometry and decode errors are counted so testbenches can check them.

`timescale 1ns/1ps

module dvi_capture #(
    parameter integer WIDTH  = 640,
    parameter integer HEIGHT = 480,
    parameter         PPM_PREFIX = "frame"
) (
    input wire       clk_bit,
    input wire [3:0] tmds          // {clock, red, green, blue}
);

    reg [23:0] pixels [0:WIDTH*HEIGHT-1];

    integer frames_done     = 0;
    integer word_errors     = 0;   // clock channel lost alignment
    integer geometry_errors = 0;   // wrong line length or line count
    reg     write_ppm       = 1'b1;
    event   frame_done;

    reg [9:0] win_blue = 0, win_green = 0, win_red = 0, win_clk = 0;
    reg       locked   = 1'b0;
    integer   bit_pos  = 0;

    integer x = 0, y = -1;
    reg     prev_de    = 1'b0;
    reg     prev_vsync = 1'b1;
    reg     seen_vsync = 1'b0;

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

    task save_ppm;
        integer fd, i;
        reg [8*64-1:0] name;
        begin
            $sformat(name, "%0s_%0d.ppm", PPM_PREFIX, frames_done);
            fd = $fopen(name, "wb");
            $fwrite(fd, "P6\n%0d %0d\n255\n", WIDTH, HEIGHT);
            for (i = 0; i < WIDTH * HEIGHT; i = i + 1)
                $fwrite(fd, "%c%c%c", pixels[i][23:16], pixels[i][15:8], pixels[i][7:0]);
            $fclose(fd);
        end
    endtask

    task process_word;
        reg       de, hsync, vsync;
        begin
            de = 1'b1;
            hsync = 1'b0;
            vsync = prev_vsync;
            case (win_blue)
                10'b1101010100: begin de = 1'b0; {vsync, hsync} = 2'b00; end
                10'b0010101011: begin de = 1'b0; {vsync, hsync} = 2'b01; end
                10'b0101010100: begin de = 1'b0; {vsync, hsync} = 2'b10; end
                10'b1010101011: begin de = 1'b0; {vsync, hsync} = 2'b11; end
                default: ;
            endcase

            if (de) begin
                if (!prev_de) begin
                    x = 0;
                    if (seen_vsync) begin
                        y = 0;
                        seen_vsync = 1'b0;
                    end else begin
                        y = y + 1;
                    end
                end
                if (x < WIDTH && y >= 0 && y < HEIGHT)
                    pixels[y * WIDTH + x] = {decode(win_red), decode(win_green), decode(win_blue)};
                x = x + 1;
            end else begin
                if (prev_de && x != WIDTH && y >= 0) begin
                    $display("dvi_capture: line %0d has %0d pixels", y, x);
                    geometry_errors = geometry_errors + 1;
                end
                // Start of vsync pulse (active low) ends the frame.
                if (prev_vsync && !vsync) begin
                    if (y == HEIGHT - 1) begin
                        if (write_ppm) save_ppm;
                        frames_done = frames_done + 1;
                        -> frame_done;
                    end else if (y >= 0) begin
                        $display("dvi_capture: frame ended after %0d lines", y + 1);
                        geometry_errors = geometry_errors + 1;
                    end
                    seen_vsync = 1'b1;
                end
                prev_vsync = vsync;
            end
            prev_de = de;
        end
    endtask

    task take_bits;
        begin
            win_blue  = {tmds[0], win_blue[9:1]};
            win_green = {tmds[1], win_green[9:1]};
            win_red   = {tmds[2], win_red[9:1]};
            win_clk   = {tmds[3], win_clk[9:1]};

            if (!locked) begin
                if (win_clk == 10'b0000011111) begin
                    locked  = 1'b1;
                    bit_pos = 0;
                    process_word;
                end
            end else begin
                bit_pos = bit_pos + 1;
                if (bit_pos == 10) begin
                    bit_pos = 0;
                    if (win_clk != 10'b0000011111) begin
                        word_errors = word_errors + 1;
                        locked = 1'b0;
                    end else begin
                        process_word;
                    end
                end
            end
        end
    endtask

    // Sample a quarter bit-clock after each edge.
    always @(posedge clk_bit) begin #2; take_bits; end
    always @(negedge clk_bit) begin #2; take_bits; end

endmodule
