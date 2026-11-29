// End-to-end simulation of the Colorlight i5 bring-up design: HDMI output is
// captured and decoded back into frames (written as build/sim/*.ppm), and the
// button board drives the clock controller while the LED boards are checked.

`timescale 1ns/1ps

module tb_bringup_top;

    reg        clk_25 = 1'b0;
    always #20 clk_25 = !clk_25;

    reg  [7:0] btn = 8'd0;
    wire [7:0] led_addr_hi, led_addr_lo, led_data, led_status;
    wire [3:0] gpdi_dp;
    wire       led_n, uart_tx;

    bringup_top #(.DEBOUNCE_MS(1)) dut (
        .clk_25      (clk_25),
        .led_n       (led_n),
        .led_addr_hi (led_addr_hi),
        .led_addr_lo (led_addr_lo),
        .led_data    (led_data),
        .led_status  (led_status),
        .btn         (btn),
        .gpdi_dp     (gpdi_dp),
        .uart_tx     (uart_tx),
        .uart_rx     (1'b1)
    );

    dvi_capture #(.PPM_PREFIX("bringup")) capture (
        .clk_bit (dut.clk_bit),
        .tmds    (gpdi_dp)
    );

    wire [15:0] led_addr = {led_addr_hi, led_addr_lo};
    wire        running  = led_status[3];
    wire        sync     = led_status[0];

    integer errors = 0;

    task check(input cond, input [8*56-1:0] what);
        begin
            if (!cond) begin
                $display("FAIL %0s (addr=%04x status=%08b)", what, led_addr, led_status);
                errors = errors + 1;
            end
        end
    endtask

    // Hold a button long enough for the 1 ms debounce, then release it.
    task press(input integer which);
        begin
            btn[which] = 1'b1;
            #1_200_000;
            btn[which] = 1'b0;
            #1_200_000;
        end
    endtask

    function [23:0] pixel(input integer px, input integer py);
        pixel = capture.pixels[py * 640 + px];
    endfunction

    reg [15:0] addr_before;
    integer    n, b;

    initial begin
        // ---- Frame 0: colour bars --------------------------------------
        @(capture.frame_done);
        $display("frame %0d captured", capture.frames_done);
        check(pixel(40,  240) == 24'hffffff, "bar 0 is white");
        check(pixel(120, 240) == 24'hffff00, "bar 1 is yellow");
        check(pixel(200, 240) == 24'hff00ff, "bar 2 is magenta");
        check(pixel(280, 240) == 24'hff0000, "bar 3 is red");
        check(pixel(360, 240) == 24'h00ffff, "bar 4 is cyan");
        check(pixel(440, 240) == 24'h00ff00, "bar 5 is green");
        check(pixel(520, 240) == 24'h0000ff, "bar 6 is blue");
        check(pixel(600, 240) == 24'h000000, "bar 7 is black");
        check(pixel(0, 0) == 24'hffffff && pixel(639, 479) == 24'h000000, "frame corners");

        // ---- Running at full speed: bus advances -----------------------
        check(running, "running after reset");
        addr_before = led_addr;
        #100_000;
        check(led_addr != addr_before, "bus advances while running");

        // ---- Stop ------------------------------------------------------
        press(0);
        check(!running, "stopped by button 0");
        addr_before = led_addr;
        #2_000_000;
        check(led_addr == addr_before, "bus frozen while stopped");

        // ---- Single cycle steps ----------------------------------------
        for (n = 0; n < 3; n = n + 1) begin
            addr_before = led_addr;
            press(1);
            check(led_addr == addr_before + 1, "button 1 steps one cycle");
        end

        // ---- Instruction steps: stop at the next sync ------------------
        for (n = 0; n < 3; n = n + 1) begin
            addr_before = led_addr;
            press(2);
            check(sync && led_addr[1:0] == 2'b00, "button 2 stops on sync");
            check(led_addr - addr_before >= 1 && led_addr - addr_before <= 4, "instruction step length");
        end

        // ---- Speed down to 10 Hz shows on the status LEDs --------------
        for (n = 0; n < 4; n = n + 1) press(3);
        check(led_status[6:4] == 3'd3, "speed 3 shown on status LEDs");

        // ---- Bus pattern on screen -------------------------------------
        for (n = 0; n < 3; n = n + 1) press(6);
        @(capture.frame_done);    // may contain the pattern switch mid-frame
        @(capture.frame_done);
        $display("frame %0d captured, bus=%04x", capture.frames_done, led_addr);
        for (b = 0; b < 16; b = b + 1)
            check(pixel((15 - b) * 40 + 20, 240) == (led_addr[b] ? 24'h10ff10 : 24'h103010),
                  "bus bit cell matches address LEDs");

        check(capture.word_errors == 0,     "no TMDS word alignment errors");
        check(capture.geometry_errors == 0, "640x480 geometry");

        if (errors == 0) $display("PASS tb_bringup_top");
        else             $display("FAIL tb_bringup_top: %0d errors", errors);
        $finish;
    end

    // Safety net.
    initial begin
        #200_000_000;
        $display("FAIL tb_bringup_top: timeout");
        $finish;
    end

endmodule
