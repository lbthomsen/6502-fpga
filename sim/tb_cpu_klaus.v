// Runs Klaus Dormann's 6502 functional test on cpu_6502.
// The test traps (jmp *) on failure; success is the trap at $3469.
// Fetch the binary first: sim/vectors/fetch.sh

`timescale 1ns/1ps

module tb_cpu_klaus;

    localparam [15:0] START_ADDR   = 16'h0400;
    localparam [15:0] SUCCESS_ADDR = 16'h3469;
    localparam integer MAX_CYCLES  = 200_000_000;

    reg clk = 1'b0;
    reg rst = 1'b1;
    reg load_state = 1'b0;

    reg  [7:0] mem [0:65535];
    wire [15:0] addr;
    wire [7:0]  data_out;
    wire        rw, sync;
    wire [7:0]  data_in = mem[addr];
    wire [15:0] reg_pc;
    wire [7:0]  reg_a, reg_x, reg_y, reg_s, reg_p;

    cpu_6502 dut (
        .clk(clk), .rst(rst), .ce(1'b1),
        .addr(addr), .data_out(data_out), .rw(rw), .sync(sync), .data_in(data_in),
        .rdy(1'b1), .irq_n(1'b1), .nmi_n(1'b1),
        .load_state(load_state), .load_pc(START_ADDR), .load_a(8'd0), .load_x(8'd0),
        .load_y(8'd0), .load_s(8'hff), .load_p(8'h04),
        .reg_pc(reg_pc), .reg_a(reg_a), .reg_x(reg_x), .reg_y(reg_y), .reg_s(reg_s), .reg_p(reg_p)
    );

    always @(posedge clk) begin
        if (!rst && !load_state && !rw) mem[addr] <= data_out;
    end

    integer errors = 0;
    integer cycles = 0;
    integer instructions = 0;
    integer reset_cycles;
    reg [15:0] last_fetch = 16'hffff;
    reg [7:0]  saved_lo, saved_hi;

    task tick;
        begin
            #5 clk = 1'b1;
            #5 clk = 1'b0;
        end
    endtask

    initial begin
        $readmemh("klaus.hex", mem);

        // ---- Reset sequence: 7 cycles, then the fetch from the vector ---------
        saved_lo = mem[16'hfffc];
        saved_hi = mem[16'hfffd];
        mem[16'hfffc] = 8'h00;
        mem[16'hfffd] = 8'h04;
        tick; tick;
        rst = 1'b0;
        reset_cycles = 0;
        tick;                              // first (forced) opcode fetch
        reset_cycles = 1;
        while (!(sync && addr == 16'h0400) && reset_cycles < 20) begin
            tick;
            reset_cycles = reset_cycles + 1;
        end
        if (reset_cycles != 7) begin
            $display("FAIL reset took %0d cycles, expected 7", reset_cycles);
            errors = errors + 1;
        end
        if (reg_s != 8'hfd || !reg_p[2]) begin
            $display("FAIL after reset s=%02x p=%02x, expected s=fd, i set", reg_s, reg_p);
            errors = errors + 1;
        end
        mem[16'hfffc] = saved_lo;
        mem[16'hfffd] = saved_hi;

        // ---- Functional test ---------------------------------------------------
        load_state = 1'b1;
        tick;
        load_state = 1'b0;

        while (cycles < MAX_CYCLES) begin
            if (sync) begin
                if (addr == last_fetch) begin
                    // Trap: same opcode address twice in a row.
                    if (addr == SUCCESS_ADDR) begin
                        $display("functional test reached success trap at %04x", addr);
                    end else begin
                        $display("FAIL functional test trapped at %04x (a=%02x x=%02x y=%02x s=%02x p=%02x)",
                                 addr, reg_a, reg_x, reg_y, reg_s, reg_p);
                        errors = errors + 1;
                    end
                    cycles = MAX_CYCLES + 1;
                end
                last_fetch   = addr;
                instructions = instructions + 1;
            end
            if (cycles <= MAX_CYCLES) begin
                tick;
                cycles = cycles + 1;
            end
        end
        if (cycles == MAX_CYCLES) begin
            $display("FAIL no trap within %0d cycles, pc=%04x", MAX_CYCLES, reg_pc);
            errors = errors + 1;
        end

        $display("%0d instructions", instructions);
        if (errors == 0) $display("PASS tb_cpu_klaus");
        else             $display("FAIL tb_cpu_klaus: %0d errors", errors);
        $finish;
    end

endmodule
