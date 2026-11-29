// Apple-1 style machine on the Colorlight i5.
//
//   Terminal   extension board debugger serial port, 115200 8N1
//              (Ctrl-R resets the CPU)
//   RAM        64 KB of block RAM
//   LED boards address high/low, data and status, as in bringup_top
//              status: 0 sync, 1 rw, 2 cpu_ce, 3 running, 4..6 speed, 7 heartbeat
//   Buttons    0 run/stop  1 step cycle  2 step instruction
//              3 slower    4 faster      5 reset
//   HDMI       not used yet

module apple1_top #(
    parameter integer DEBOUNCE_MS = 10
) (
    input  wire       clk_25,
    output wire       led_n,
    output wire [7:0] led_addr_hi,
    output wire [7:0] led_addr_lo,
    output wire [7:0] led_data,
    output wire [7:0] led_status,
    input  wire [7:0] btn,
    output wire [3:0] gpdi_dp,
    output wire       uart_tx,
    input  wire       uart_rx
);

    localparam integer CLK_HZ = 25_000_000;

    wire clk = clk_25;

    reg [3:0] por_count = 4'd0;
    wire      por       = !por_count[3];
    always @(posedge clk) if (por) por_count <= por_count + 1'b1;

    wire [7:0] btn_pressed;
    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : gen_btn
            wire level, pressed;
            debounce #(.CLK_HZ(CLK_HZ), .STABLE_MS(DEBOUNCE_MS)) db (
                .clk(clk), .in_raw(btn[i]), .level(level), .pressed(pressed)
            );
            assign btn_pressed[i] = pressed;
        end
    endgenerate

    // 1 MHz machine clock enable.
    reg [4:0] machine_div = 5'd0;
    reg       machine_ce  = 1'b0;
    always @(posedge clk) begin
        machine_ce  <= (machine_div == 5'd24);
        machine_div <= (machine_div == 5'd24) ? 5'd0 : machine_div + 1'b1;
    end

    wire        cpu_ce, running;
    wire [2:0]  speed_sel;
    wire [15:0] bus_addr;
    wire [7:0]  bus_data;
    wire        bus_rw, bus_sync;

    clock_control #(.CLK_HZ(CLK_HZ)) clock_ctl (
        .clk(clk), .rst(por), .machine_ce(machine_ce), .sync(bus_sync),
        .run_toggle(btn_pressed[0]), .step_cycle(btn_pressed[1]), .step_instr(btn_pressed[2]),
        .speed_down(btn_pressed[3]), .speed_up(btn_pressed[4]),
        .cpu_ce(cpu_ce), .running(running), .speed_sel(speed_sel)
    );

    wire [15:0] ram_addr;
    wire [7:0]  ram_wdata;
    wire        ram_we;
    reg  [7:0]  ram_rdata = 8'd0;

    apple1 #(.CLK_HZ(CLK_HZ)) machine (
        .clk(clk), .rst(por || btn_pressed[5]), .cpu_ce(cpu_ce),
        .uart_rx(uart_rx), .uart_tx(uart_tx),
        .ram_addr(ram_addr), .ram_wdata(ram_wdata), .ram_we(ram_we), .ram_rdata(ram_rdata),
        .bus_addr(bus_addr), .bus_data(bus_data), .bus_rw(bus_rw), .bus_sync(bus_sync),
        .cpu_pc()
    );

    // 64 KB block RAM.
    reg [7:0] ram [0:65535];
    always @(posedge clk) begin
        if (ram_we) ram[ram_addr] <= ram_wdata;
        ram_rdata <= ram[ram_addr];
    end

    // Lights.
    reg [19:0] ce_stretch = 20'd0;
    always @(posedge clk) begin
        if (cpu_ce)               ce_stretch <= 20'hfffff;
        else if (ce_stretch != 0) ce_stretch <= ce_stretch - 1'b1;
    end

    reg [24:0] heartbeat = 25'd0;
    always @(posedge clk) heartbeat <= heartbeat + 1'b1;

    assign led_addr_hi = bus_addr[15:8];
    assign led_addr_lo = bus_addr[7:0];
    assign led_data    = bus_data;
    assign led_status  = {heartbeat[24], speed_sel, running, ce_stretch != 0, bus_rw, bus_sync};
    assign led_n       = !heartbeat[24];

    // HDMI: idle for now (a text display will come later).
    assign gpdi_dp = 4'b0000;

endmodule
