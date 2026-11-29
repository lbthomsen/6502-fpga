// Behavioural simulation models for the ECP5 primitives we use.
// Not for synthesis: yosys provides the real cells.

`timescale 1ns/1ps

// PLL: ignores CLKI and generates the clocks from the divider parameters,
// assuming a 25 MHz input. CLKOP and CLKOS rise together at the VCO's
// common edges, matching the zero-phase settings used in pll_25.
module EHXPLLL #(
    parameter PLLRST_ENA = "DISABLED", parameter INTFB_WAKE = "DISABLED",
    parameter STDBY_ENABLE = "DISABLED", parameter DPHASE_SOURCE = "DISABLED",
    parameter OUTDIVIDER_MUXA = "DIVA", parameter OUTDIVIDER_MUXB = "DIVB",
    parameter OUTDIVIDER_MUXC = "DIVC", parameter OUTDIVIDER_MUXD = "DIVD",
    parameter integer CLKI_DIV = 1,
    parameter CLKOP_ENABLE = "ENABLED", parameter integer CLKOP_DIV = 8,
    parameter integer CLKOP_CPHASE = 0, parameter integer CLKOP_FPHASE = 0,
    parameter CLKOS_ENABLE = "DISABLED", parameter integer CLKOS_DIV = 8,
    parameter integer CLKOS_CPHASE = 0, parameter integer CLKOS_FPHASE = 0,
    parameter CLKOS2_ENABLE = "DISABLED", parameter integer CLKOS2_DIV = 8,
    parameter integer CLKOS2_CPHASE = 0, parameter integer CLKOS2_FPHASE = 0,
    parameter CLKOS3_ENABLE = "DISABLED", parameter integer CLKOS3_DIV = 8,
    parameter integer CLKOS3_CPHASE = 0, parameter integer CLKOS3_FPHASE = 0,
    parameter FEEDBK_PATH = "CLKOP", parameter integer CLKFB_DIV = 1
) (
    input  wire CLKI, CLKFB, RST, STDBY, PHASESEL0, PHASESEL1, PHASEDIR,
    input  wire PHASESTEP, PHASELOADREG, PLLWAKESYNC, ENCLKOP,
    output reg  CLKOP = 1'b0,
    output reg  CLKOS = 1'b0,
    output wire CLKOS2, CLKOS3, CLKINTFB,
    output reg  LOCK = 1'b0
);
    // VCO period in ps for a 25 MHz (40000 ps) reference.
    localparam integer VCO_PS = 40000 * CLKI_DIV / (CLKFB_DIV * CLKOP_DIV);

    assign CLKOS2 = 1'b0;
    assign CLKOS3 = 1'b0;
    assign CLKINTFB = 1'b0;

    integer vco_count = 0;
    initial begin
        #1000;
        LOCK = 1'b1;
    end

    // Half-VCO-period tick; each output toggles every DIV/2 VCO periods.
    // Both dividers used here are odd, so step in half VCO periods.
    always begin
        #(VCO_PS / 2.0 / 1000.0);
        vco_count = vco_count + 1;
        if (vco_count % CLKOP_DIV == 0) CLKOP = !CLKOP;
        if (vco_count % CLKOS_DIV == 0) CLKOS = !CLKOS;
    end
endmodule

// DDR output: D0 is driven while SCLK is high, D1 while it is low, both
// captured on the rising edge (one SCLK of latency, as the real cell).
module ODDRX1F (
    input  wire SCLK,
    input  wire RST,
    input  wire D0,
    input  wire D1,
    output wire Q
);
    reg d0_r = 1'b0, d1_r = 1'b0;
    always @(posedge SCLK) begin
        d0_r <= D0;
        d1_r <= D1;
    end
    assign Q = SCLK ? d0_r : d1_r;
endmodule
