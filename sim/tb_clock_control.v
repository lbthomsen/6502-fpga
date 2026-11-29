// Checks clock_control: full-speed follow, stop, single cycle step,
// instruction step to the next sync, and the slow rate generator.
// A counter stands in for the CPU; sync is high every 4th cycle.

`timescale 1ns/1ps

module tb_clock_control;

    localparam integer CLK_HZ = 100_000;   // small so slow speeds sim quickly

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = !clk;

    reg machine_ce = 1'b0;
    reg [3:0] machine_div = 4'd0;
    always @(posedge clk) begin
        machine_div <= machine_div + 1'b1;
        machine_ce  <= (machine_div == 4'd15);
    end

    // Button pulses: index into buttons with the localparams below.
    reg [4:0] buttons = 5'd0;
    localparam integer RUN_TOGGLE = 0, STEP_CYCLE = 1, STEP_INSTR = 2, SPEED_UP = 3, SPEED_DOWN = 4;

    reg [15:0] cycle_count = 16'd0;
    wire       sync = (cycle_count[1:0] == 2'b00);

    wire       cpu_ce, running;
    wire [2:0] speed_sel;

    clock_control #(.CLK_HZ(CLK_HZ)) dut (
        .clk(clk), .rst(rst), .machine_ce(machine_ce), .sync(sync),
        .run_toggle(buttons[RUN_TOGGLE]), .step_cycle(buttons[STEP_CYCLE]),
        .step_instr(buttons[STEP_INSTR]), .speed_up(buttons[SPEED_UP]),
        .speed_down(buttons[SPEED_DOWN]),
        .cpu_ce(cpu_ce), .running(running), .speed_sel(speed_sel)
    );

    always @(posedge clk) if (cpu_ce) cycle_count <= cycle_count + 1'b1;

    integer errors = 0;
    integer ce_seen;
    integer n;
    reg [15:0] start_count;

    task pulse(input integer which);
        begin
            @(negedge clk); buttons[which] = 1'b1;
            @(negedge clk); buttons[which] = 1'b0;
        end
    endtask

    task wait_clocks(input integer count);
        integer k;
        begin
            for (k = 0; k < count; k = k + 1) @(posedge clk);
        end
    endtask

    task check(input cond, input [8*48-1:0] what);
        begin
            if (!cond) begin
                $display("FAIL %0s (cycle_count=%0d)", what, cycle_count);
                errors = errors + 1;
            end
        end
    endtask

    // Count cpu_ce pulses and make sure every full-speed one matches machine_ce.
    reg check_follow = 1'b0;
    always @(posedge clk) begin
        if (check_follow && cpu_ce && !machine_ce) begin
            $display("FAIL cpu_ce without machine_ce at full speed");
            errors = errors + 1;
        end
    end

    initial begin
        wait_clocks(4);
        rst = 1'b0;

        // 1. Full speed after reset: follows machine_ce (1 in 16).
        check_follow = 1'b1;
        start_count = cycle_count;
        wait_clocks(1600);
        check(running && speed_sel == 3'd7, "reset state is running at speed 7");
        check(cycle_count - start_count >= 99 && cycle_count - start_count <= 101, "full speed rate is machine_ce");
        check_follow = 1'b0;

        // 2. Stop: no more cycles.
        pulse(RUN_TOGGLE);
        wait_clocks(2);
        start_count = cycle_count;
        wait_clocks(500);
        check(!running, "stopped after run_toggle");
        check(cycle_count == start_count, "no cpu_ce while stopped");

        // 3. Single cycle steps.
        for (n = 0; n < 3; n = n + 1) begin
            start_count = cycle_count;
            pulse(STEP_CYCLE);
            wait_clocks(50);
            check(cycle_count == start_count + 1, "step_cycle gives exactly one cycle");
        end

        // 4. Instruction step: runs to the next sync, from any position.
        for (n = 0; n < 6; n = n + 1) begin
            start_count = cycle_count;
            pulse(STEP_INSTR);
            wait_clocks(200);
            check(sync, "instruction step stops on sync");
            check(cycle_count != start_count, "instruction step advances");
            check(cycle_count - start_count <= 4, "instruction step stops at first sync");
            // Mix in a cycle step so the next step starts off-sync.
            if (n % 2 == 0) begin
                pulse(STEP_CYCLE);
                wait_clocks(10);
            end
        end

        // 5. Speed selection clamps at 0 and 7.
        for (n = 0; n < 10; n = n + 1) pulse(SPEED_DOWN);
        check(speed_sel == 3'd0, "speed_down clamps at 0");
        for (n = 0; n < 10; n = n + 1) pulse(SPEED_UP);
        check(speed_sel == 3'd7, "speed_up clamps at 7");

        // 6. Slow rate: speed 4 = 100 Hz at 100 kHz clock -> 1 per 1000 clocks.
        for (n = 0; n < 3; n = n + 1) pulse(SPEED_DOWN);
        check(speed_sel == 3'd4, "speed 4 selected");
        pulse(RUN_TOGGLE);
        wait_clocks(10);
        start_count = cycle_count;
        wait_clocks(100_000);
        check(running, "running again");
        check(cycle_count - start_count >= 98 && cycle_count - start_count <= 101, "100 Hz rate");

        // 7. Steps are ignored while running.
        start_count = cycle_count;
        pulse(STEP_CYCLE);
        pulse(STEP_INSTR);
        wait_clocks(20);
        check(cycle_count - start_count <= 1, "steps ignored while running");

        if (errors == 0) $display("PASS tb_clock_control");
        else             $display("FAIL tb_clock_control: %0d errors", errors);
        $finish;
    end

endmodule
