// Run-time configurable CPU clock.
//
// The CPU and its bus peripherals run on the system clock and advance only on
// cycles where cpu_ce is high. This block decides when that happens:
//
//   running   : cpu_ce at the selected speed (speed_sel 0..7, see table).
//               At speed 7 cpu_ce follows machine_ce, which the machine top
//               level provides at the real machine rate (e.g. 1.0205 MHz for
//               the Apple IIe), so cycle timing against video stays exact.
//   halted    : no cpu_ce, except
//               step_cycle -> exactly one cpu_ce
//               step_instr -> cpu_ce (at machine_ce rate) until the CPU
//                             presents the next opcode fetch (sync high).
//
// sync must be the CPU's SYNC for the cycle currently on the bus, i.e. it is
// updated by a cpu_ce and stays stable until the next one.

module clock_control #(
    parameter integer CLK_HZ = 25_000_000
) (
    input  wire       clk,
    input  wire       rst,

    input  wire       machine_ce,     // full-speed enable from the machine
    input  wire       sync,           // CPU SYNC for the pending cycle

    input  wire       run_toggle,     // one-clock pulses
    input  wire       step_cycle,
    input  wire       step_instr,
    input  wire       speed_up,
    input  wire       speed_down,

    output wire       cpu_ce,
    output reg        running   = 1'b1,
    output reg  [2:0] speed_sel = 3'd7
);

    // Slow speeds as 32-bit phase increments: inc = hz * 2^32 / CLK_HZ.
    function [31:0] phase_inc(input integer hz);
        reg [63:0] tmp;
        begin
            tmp       = (64'd1 << 32) * hz / CLK_HZ;
            phase_inc = tmp[31:0];
        end
    endfunction

    reg [31:0] inc;
    always @(*) begin
        case (speed_sel)
            3'd0:    inc = phase_inc(1);
            3'd1:    inc = phase_inc(2);
            3'd2:    inc = phase_inc(5);
            3'd3:    inc = phase_inc(10);
            3'd4:    inc = phase_inc(100);
            3'd5:    inc = phase_inc(1_000);
            3'd6:    inc = phase_inc(10_000);
            default: inc = 32'd0;          // speed 7 uses machine_ce
        endcase
    end

    reg [31:0] phase   = 32'd0;
    reg        rate_ce = 1'b0;

    always @(posedge clk) begin
        {rate_ce, phase} <= {1'b0, phase} + {1'b0, inc};
    end

    wire run_ce = (speed_sel == 3'd7) ? machine_ce : rate_ce;

    // Stepping state.
    reg cycle_pending  = 1'b0;
    reg instr_active   = 1'b0;
    reg instr_started  = 1'b0;

    wire instr_done = instr_started && sync;

    assign cpu_ce = running       ? run_ce :
                    cycle_pending ? 1'b1 :
                    instr_active  ? (machine_ce && !instr_done) :
                                    1'b0;

    always @(posedge clk) begin
        if (rst) begin
            running       <= 1'b1;
            speed_sel     <= 3'd7;
            cycle_pending <= 1'b0;
            instr_active  <= 1'b0;
            instr_started <= 1'b0;
        end else begin
            cycle_pending <= 1'b0;

            if (run_toggle) begin
                running      <= !running;
                instr_active <= 1'b0;
            end

            if (speed_up   && speed_sel != 3'd7) speed_sel <= speed_sel + 1'b1;
            if (speed_down && speed_sel != 3'd0) speed_sel <= speed_sel - 1'b1;

            if (!running && !instr_active) begin
                if (step_cycle) cycle_pending <= 1'b1;
                if (step_instr) begin
                    instr_active  <= 1'b1;
                    instr_started <= 1'b0;
                end
            end

            if (instr_active) begin
                if (cpu_ce)          instr_started <= 1'b1;
                else if (instr_done) instr_active  <= 1'b0;
            end
        end
    end

endmodule
