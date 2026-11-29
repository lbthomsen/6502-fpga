// Apple-1 machine on the Colorlight i5 with its HDMI text screen. Commands
// are typed over the serial port; the HDMI output is captured, decoded and
// read back as text (each 16 x 20 cell matched against the font), then
// checked line by line. Frames: build/sim/apple1_hdmi_*.ppm

`timescale 1ns/1ps

module tb_apple1_hdmi;

    localparam real BIT_NS = 1.0e9 / 115_200;

    reg clk_25 = 1'b0;
    always #20 clk_25 = !clk_25;

    reg  uart_to_dut = 1'b1;
    wire uart_from_dut;
    wire [3:0] gpdi_dp;

    apple1_top #(
        .DEBOUNCE_MS (1),
        .ROM_FILE    ("../firmware/apple1_rom.hex"),
        .FONT_FILE   ("../../rtl/video/text_font.hex")
    ) dut (
        .clk_25(clk_25), .led_n(), .led_addr_hi(), .led_addr_lo(), .led_data(), .led_status(),
        .btn(8'd0), .gpdi_dp(gpdi_dp), .uart_tx(uart_from_dut), .uart_rx(uart_to_dut)
    );

    dvi_capture #(.PPM_PREFIX("apple1_hdmi")) capture (
        .clk_bit (dut.clk_bit),
        .tmds    (gpdi_dp)
    );

    // ---- Serial terminal ------------------------------------------------------
    reg [7:0] last_rx = 8'd0;
    integer   rx_count = 0;
    reg [7:0] rx_char;
    integer   i;

    always begin
        @(negedge uart_from_dut);
        #(BIT_NS * 1.5);
        for (i = 0; i < 8; i = i + 1) begin
            rx_char[i] = uart_from_dut;
            #(BIT_NS);
        end
        last_rx  = rx_char;
        rx_count = rx_count + 1;
    end

    task send_char(input [7:0] c);
        integer b;
        begin
            uart_to_dut = 1'b0;
            #(BIT_NS);
            for (b = 0; b < 8; b = b + 1) begin
                uart_to_dut = c[b];
                #(BIT_NS);
            end
            uart_to_dut = 1'b1;
            #(BIT_NS * 2);
        end
    endtask

    task send_line(input [8*40-1:0] text);
        integer k;
        begin
            for (k = 39; k >= 0; k = k - 1)
                if (text[8*k +: 8] != 8'd0) send_char(text[8*k +: 8]);
            send_char(8'h0d);
        end
    endtask

    // Wait for the monitor prompt ('\') and for the output to go quiet.
    task wait_prompt;
        integer quiet;
        begin
            quiet = 0;
            while (!(last_rx == "\\" && quiet > 20)) begin
                #(BIT_NS * 10);
                quiet = (last_rx == "\\") ? quiet + 1 : 0;
            end
        end
    endtask

    // ---- Reading the screen back ----------------------------------------------
    reg [7:0]  font [0:511];
    reg [34:0] glyph_bits [0:63];       // 5 x 7 pattern of each character
    integer    gi, gy, gx;

    initial begin
        $readmemh("../../rtl/video/text_font.hex", font);
        for (gi = 0; gi < 64; gi = gi + 1)
            for (gy = 0; gy < 7; gy = gy + 1)
                for (gx = 0; gx < 5; gx = gx + 1)
                    glyph_bits[gi][gy * 5 + gx] = font[gi * 8 + gy][4 - gx];
    end

    // Read one character cell back from the captured frame.
    reg [34:0] cell_bits;
    integer    cy, cx, cg;
    reg [7:0]  cell_char;

    task read_cell(input integer row, input integer col);
        begin
            for (cy = 0; cy < 7; cy = cy + 1)
                for (cx = 0; cx < 5; cx = cx + 1)
                    cell_bits[cy * 5 + cx] = capture.pixels[(row * 20 + 3 + 2 * cy) * 640 +
                                                            col * 16 + 3 + 2 * cx] != 24'd0;
            cell_char = "?";
            cg = 0;
            while (cg < 64) begin
                if (glyph_bits[cg] == cell_bits) cell_char = cg + 8'h20;
                cg = cg + 1;
            end
        end
    endtask

    integer errors = 0;

    // Compare screen row with text (left aligned, rest blank). A trailing
    // '@' (the blinking cursor) is accepted in place of a blank.
    task check_row(input integer row, input [8*40-1:0] text);
        integer n, c;
        reg [7:0] got, want;
        reg [8*40-1:0] line;
        reg bad;
        begin
            n = 40;
            while (n > 0 && text[8*(n-1) +: 8] == 8'd0) n = n - 1;
            bad  = 1'b0;
            line = 0;
            for (c = 0; c < 40; c = c + 1) begin
                read_cell(row, c);
                got  = cell_char;
                want = (c < n) ? text[8*(n-1-c) +: 8] : " ";
                line = {line[8*39-1:0], got};
                if (got != want && !(want == " " && got == "@")) bad = 1'b1;
            end
            if (bad) begin
                $display("FAIL row %0d: \"%0s\"", row, line);
                $display("     expected \"%0s\"", text);
                errors = errors + 1;
            end else begin
                $display("ok   row %0d: \"%0s\"", row, line);
            end
        end
    endtask

    task next_frame;
        begin
            @(capture.frame_done);
            @(capture.frame_done);       // a whole frame after the last change
        end
    endtask

    initial begin
        capture.write_ppm = 1'b0;

        // ---- Start-up banner and a short dump ---------------------------------
        wait_prompt;
        send_line("300.317");
        wait_prompt;
        capture.write_ppm = 1'b1;
        next_frame;
        capture.write_ppm = 1'b0;
        check_row(0, "");
        check_row(1, "6502-FPGA MONITOR");
        check_row(2, "\\300.317");
        check_row(3, "0300: 00 00 00 00 00 00 00 00");
        check_row(4, "0308: 00 00 00 00 00 00 00 00");
        check_row(5, "0310: 00 00 00 00 00 00 00 00");
        check_row(6, "\\");
        check_row(7, "");

        // ---- Scrolling: 32 more lines push the screen up by 16 -----------------
        send_line("0.FF");
        wait_prompt;
        capture.write_ppm = 1'b1;
        next_frame;
        capture.write_ppm = 1'b0;
        check_row(0,  "0048: 00 00 00 00 00 00 00 00");
        check_row(21, "00F0: 00 00 00 00 00 00 00 00");
        check_row(22, "00F8: 00 00 00 00 00 00 00 00");
        check_row(23, "\\");

        // ---- Ctrl-L clears the screen --------------------------------------------
        send_char(8'h0c);
        #(1_000_000);
        next_frame;
        check_row(0,  "");
        check_row(12, "");
        check_row(23, "");

        if (capture.word_errors != 0 || capture.geometry_errors != 0) begin
            $display("FAIL HDMI stream errors");
            errors = errors + 1;
        end
        if (errors == 0) $display("PASS tb_apple1_hdmi");
        else             $display("FAIL tb_apple1_hdmi: %0d errors", errors);
        $finish;
    end

    initial begin
        #400_000_000;
        $display("FAIL tb_apple1_hdmi: timeout");
        $finish;
    end

endmodule
