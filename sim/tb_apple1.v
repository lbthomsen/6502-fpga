// Apple-1 style machine, driven through its serial terminal: types monitor
// and BASIC commands at 115200 baud and checks what comes back.
// Transcript: build/sim/apple1_terminal.txt

`timescale 1ns/1ps

module tb_apple1;

    localparam integer CLK_HZ  = 12_000_000;
    localparam integer BAUD    = 115_200;
    localparam real    CLK_NS  = 1.0e9 / CLK_HZ;
    localparam real    BIT_NS  = 1.0e9 / BAUD;

    reg clk = 1'b0;
    always #(CLK_NS / 2) clk = !clk;

    reg rst = 1'b1;

    // 1 MHz machine clock enable.
    reg [3:0] ce_div = 4'd0;
    reg       cpu_ce = 1'b0;
    always @(posedge clk) begin
        cpu_ce <= (ce_div == 4'd11);
        ce_div <= (ce_div == 4'd11) ? 4'd0 : ce_div + 1'b1;
    end

    // RAM with one clock of read latency, like block RAM or SPRAM.
    reg  [7:0]  ram [0:65535];
    wire [15:0] ram_addr;
    wire [7:0]  ram_wdata;
    wire        ram_we;
    reg  [7:0]  ram_rdata = 8'd0;
    always @(posedge clk) begin
        if (ram_we) ram[ram_addr] <= ram_wdata;
        ram_rdata <= ram[ram_addr];
    end

    reg  uart_to_dut = 1'b1;
    wire uart_from_dut;
    wire [15:0] cpu_pc;

    apple1 #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .ROM_FILE("../firmware/apple1_rom.hex")) dut (
        .clk(clk), .rst(rst), .cpu_ce(cpu_ce),
        .uart_rx(uart_to_dut), .uart_tx(uart_from_dut),
        .display_char(), .display_strobe(), .display_clear(), .display_busy(1'b0),
        .ram_addr(ram_addr), .ram_wdata(ram_wdata), .ram_we(ram_we), .ram_rdata(ram_rdata),
        .bus_addr(), .bus_data(), .bus_rw(), .bus_sync(), .cpu_pc(cpu_pc)
    );

    // ---- Terminal: receive -------------------------------------------------
    reg [8*4096-1:0] screen = 0;       // everything received, newest char lowest
    integer          received = 0;
    integer          transcript;
    reg [7:0]        rx_char;
    integer          i;

    always begin
        @(negedge uart_from_dut);
        #(BIT_NS * 1.5);
        for (i = 0; i < 8; i = i + 1) begin
            rx_char[i] = uart_from_dut;
            #(BIT_NS);
        end
        screen   = {screen[8*4095-1:0], rx_char};
        received = received + 1;
        $fwrite(transcript, "%c", rx_char);
        $fflush(transcript);
    end

    // ---- Terminal: send ------------------------------------------------------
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

    task send_line(input [8*80-1:0] text);
        integer k;
        reg started;
        begin
            started = 1'b0;
            for (k = 79; k >= 0; k = k - 1) begin
                if (text[8*k +: 8] != 8'd0) started = 1'b1;
                if (started && text[8*k +: 8] != 8'd0) send_char(text[8*k +: 8]);
            end
            send_char(8'h0d);
        end
    endtask

    // True if the last n received characters end with pattern.
    function ends_with(input [8*40-1:0] pattern, input integer n);
        integer j;
        begin
            ends_with = 1'b1;
            for (j = 0; j < n; j = j + 1)
                if (screen[8*j +: 8] != pattern[8*j +: 8]) ends_with = 1'b0;
        end
    endfunction

    // Wait until the output contains text (checked as it arrives).
    integer errors = 0;
    task wait_for(input [8*40-1:0] pattern, input integer unused, input real timeout_ms);
        real    t_end;
        integer n;
        begin
            n = 40;
            while (n > 0 && pattern[8*(n-1) +: 8] == 8'd0) n = n - 1;
            t_end = $realtime + timeout_ms * 1.0e6;
            while (!ends_with(pattern, n) && $realtime < t_end) #(BIT_NS);
            if (!ends_with(pattern, n)) begin
                $display("FAIL expected \"%0s\" (pc=%04x)", pattern, cpu_pc);
                errors = errors + 1;
            end else begin
                $display("ok   \"%0s\"", pattern);
            end
        end
    endtask

    initial begin
        transcript = $fopen("apple1_terminal.txt", "w");
        #(CLK_NS * 20);
        rst = 1'b0;

        // ---- Monitor -----------------------------------------------------------
        wait_for("6502-FPGA MONITOR\r\n\\", 21, 20.0);

        // Examine, store, dump.
        send_line("300: A9 48 20 03 F8 A9 49 20 03 F8 60");
        wait_for("0300:00\r\n\\", 10, 30.0);
        send_line("300.30A");
        wait_for("0300: A9 48 20 03 F8 A9 49 20\r\n0308: 03 F8 60\r\n\\", 44, 30.0);

        // Run it: prints HI and returns to the monitor.
        send_line("300R");
        wait_for("0300:A9\r\nHI\r\n\\", 14, 30.0);

        // Lower case and rubout (backspace) are accepted.
        send_line({"f80", 8'h08, "00"});
        wait_for("F800:4C\r\n\\", 10, 30.0);

        // ---- Integer BASIC -------------------------------------------------------
        send_line("E000R");
        wait_for("E000:4C\r\n\r\n>", 12, 30.0);
        // BASIC treats a key typed while it works as "break", so each line
        // waits for the prompt (as typing on a real Apple-1 would).
        send_line("10 FOR I=1 TO 5");
        wait_for(">", 0, 500.0);
        send_line("20 PRINT I*I;\" \";");
        wait_for(">", 0, 500.0);
        send_line("30 NEXT I");
        wait_for(">", 0, 500.0);
        send_line("40 PRINT");
        wait_for(">", 0, 500.0);
        send_line("50 PRINT 6502*2");
        wait_for(">", 0, 500.0);
        send_line("60 END");
        wait_for(">", 0, 500.0);
        send_line("LIST");
        wait_for("60 END \r\n", 0, 100.0);
        wait_for(">", 0, 500.0);
        send_line("RUN");
        wait_for("1 4 9 16 25 \r\n13004\r\n\r\n>", 0, 500.0);
        wait_for(">", 0, 500.0);
        // HIMEM high byte: $D0 = 208 (patched from $10 for 4 KB).
        send_line("PRINT PEEK(77)");
        wait_for("208\r\n", 0, 100.0);
        wait_for(">", 0, 500.0);

        // ---- Ctrl-R resets back to the monitor -------------------------------
        send_char(8'h12);
        wait_for("6502-FPGA MONITOR\r\n\\", 21, 20.0);

        $display("%0d characters received (transcript: apple1_terminal.txt)", received);
        if (errors == 0) $display("PASS tb_apple1");
        else             $display("FAIL tb_apple1: %0d errors", errors);
        $fclose(transcript);
        $finish;
    end

endmodule
