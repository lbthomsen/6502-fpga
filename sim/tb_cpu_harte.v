// Cycle-by-cycle check of cpu_6502 against Tom Harte's single-step tests
// (recorded from a real NMOS 6502). For every test the address, data and
// direction of each bus cycle are compared, then the final registers and
// memory. Build the vectors with: make sim_cpu_harte (needs fetch.sh harte).

`timescale 1ns/1ps

module tb_cpu_harte;

    localparam integer MAX_WORDS  = 56_000_000;
    localparam integer MAX_REPORT = 20;

    reg clk = 1'b0;
    reg load_state = 1'b0;

    reg [31:0] vec [0:MAX_WORDS-1];
    reg [7:0]  mem [0:65535];

    reg [15:0] init_pc;
    reg [7:0]  init_a, init_x, init_y, init_s, init_p;

    wire [15:0] addr;
    wire [7:0]  data_out;
    wire        rw, sync;
    wire [7:0]  data_in = mem[addr];
    wire [15:0] reg_pc;
    wire [7:0]  reg_a, reg_x, reg_y, reg_s, reg_p;

    cpu_6502 dut (
        .clk(clk), .rst(1'b0), .ce(1'b1),
        .addr(addr), .data_out(data_out), .rw(rw), .sync(sync), .data_in(data_in),
        .rdy(1'b1), .irq_n(1'b1), .nmi_n(1'b1),
        .load_state(load_state), .load_pc(init_pc), .load_a(init_a), .load_x(init_x),
        .load_y(init_y), .load_s(init_s), .load_p(init_p),
        .reg_pc(reg_pc), .reg_a(reg_a), .reg_x(reg_x), .reg_y(reg_y), .reg_s(reg_s), .reg_p(reg_p)
    );

    always @(posedge clk) begin
        if (!load_state && !rw) mem[addr] <= data_out;
    end

    task tick;
        begin
            #5 clk = 1'b1;
            #5 clk = 1'b0;
        end
    endtask

    integer pos = 0;
    integer tests = 0, failed = 0, reported = 0;
    integer n_init, n_cycles, n_final, k;
    integer op_tests [0:255];
    integer op_fails [0:255];
    reg [7:0]  opcode;
    reg [31:0] w;
    reg [15:0] exp_pc;
    reg [7:0]  exp_a, exp_x, exp_y, exp_s, exp_p;
    reg        bad;
    reg [8*200-1:0] why;

    function is_jam(input [7:0] op);
        is_jam = (op[3:0] == 4'h2) && (op[7:4] <= 4'h7 || op == 8'h92 || op == 8'hb2 ||
                                       op == 8'hd2 || op == 8'hf2);
    endfunction

    task fail(input [8*200-1:0] msg);
        begin
            if (!bad) why = msg;
            bad = 1'b1;
        end
    endtask

    initial begin
        for (k = 0; k < 256; k = k + 1) begin
            op_tests[k] = 0;
            op_fails[k] = 0;
        end
        $readmemh("harte.hex", vec);

        while (vec[pos] != 32'd0) begin
            w        = vec[pos];
            opcode   = w[31:24];
            n_init   = w[23:16];
            n_cycles = w[15:8];
            n_final  = w[7:0];
            pos = pos + 1;

            {init_pc, init_a, init_x} = vec[pos];
            {init_y, init_s, init_p}  = vec[pos + 1][31:8];
            pos = pos + 2;
            for (k = 0; k < n_init; k = k + 1) begin
                mem[vec[pos][31:16]] = vec[pos][15:8];
                pos = pos + 1;
            end

            load_state = 1'b1;
            tick;
            load_state = 1'b0;
            bad = 1'b0;

            for (k = 0; k < n_cycles; k = k + 1) begin
                w = vec[pos];
                pos = pos + 1;
                #1;
                if (addr !== w[31:16] || rw !== w[0] || (rw ? data_in : data_out) !== w[15:8]) begin
                    if (!bad)
                        $sformat(why, "cycle %0d: got %04x %02x %s, expected %04x %02x %s", k + 1,
                                 addr, rw ? data_in : data_out, rw ? "r" : "w",
                                 w[31:16], w[15:8], w[0] ? "r" : "w");
                    bad = 1'b1;
                end
                if (k == 0 && !sync) fail("sync low on opcode fetch");
                if (k != 0 && sync)  fail("sync high after opcode fetch");
                tick;
            end
            #1;
            if (!sync && !is_jam(opcode)) fail("instruction did not end after the expected cycle count");

            {exp_pc, exp_a, exp_x} = vec[pos];
            {exp_y, exp_s, exp_p}  = vec[pos + 1][31:8];
            pos = pos + 2;
            if (reg_pc !== exp_pc || reg_a !== exp_a || reg_x !== exp_x || reg_y !== exp_y ||
                reg_s !== exp_s || reg_p !== (exp_p | 8'h30)) begin
                if (!bad)
                    $sformat(why, "final pc=%04x a=%02x x=%02x y=%02x s=%02x p=%02x, expected pc=%04x a=%02x x=%02x y=%02x s=%02x p=%02x",
                             reg_pc, reg_a, reg_x, reg_y, reg_s, reg_p,
                             exp_pc, exp_a, exp_x, exp_y, exp_s, exp_p | 8'h30);
                bad = 1'b1;
            end
            for (k = 0; k < n_final; k = k + 1) begin
                if (mem[vec[pos][31:16]] !== vec[pos][15:8]) begin
                    if (!bad)
                        $sformat(why, "memory %04x = %02x, expected %02x",
                                 vec[pos][31:16], mem[vec[pos][31:16]], vec[pos][15:8]);
                    bad = 1'b1;
                end
                pos = pos + 1;
            end

            tests = tests + 1;
            op_tests[opcode] = op_tests[opcode] + 1;
            if (bad) begin
                failed = failed + 1;
                op_fails[opcode] = op_fails[opcode] + 1;
                if (reported < MAX_REPORT) begin
                    $display("opcode %02x (pc=%04x a=%02x x=%02x y=%02x s=%02x p=%02x): %0s",
                             opcode, init_pc, init_a, init_x, init_y, init_s, init_p, why);
                    reported = reported + 1;
                end
            end
        end

        for (k = 0; k < 256; k = k + 1)
            if (op_fails[k] != 0)
                $display("opcode %02x: %0d of %0d tests failed", k, op_fails[k], op_tests[k]);

        $display("%0d tests, %0d failed", tests, failed);
        if (failed == 0 && tests > 0) $display("PASS tb_cpu_harte");
        else                          $display("FAIL tb_cpu_harte");
        $finish;
    end

endmodule
