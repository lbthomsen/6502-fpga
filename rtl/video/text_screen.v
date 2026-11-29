// 40 x 24 text terminal for a 640 x 480 display, in the style of the Apple-1:
// upper case characters $20-$5F (lower case shown as upper case), a blinking
// '@' cursor, carriage return, scrolling at the bottom, and a clear input
// (the Apple-1's CLEAR SCREEN key). Backspace moves the cursor left.
//
// Each character cell is 16 x 20 pixels; the 5 x 7 font is drawn with 2 x 2
// pixels at offset (3, 3).
//
// Characters are accepted when busy is low. Clearing a line on scroll takes
// 40 clocks, clearing the screen about 1500.
//
// Rendering: x, y, de, hsync and vsync from video_timing go in; pixel, de,
// hsync and vsync come out 3 clocks later, aligned with each other.

module text_screen #(
    parameter FONT_FILE = "rtl/video/text_font.hex",
    parameter integer CLK_HZ = 25_000_000
) (
    input  wire        clk,
    input  wire        rst,

    // Character input.
    input  wire [6:0]  char_in,
    input  wire        char_valid,
    input  wire        clear,
    output wire        busy,

    // Video.
    input  wire [11:0] x,
    input  wire [11:0] y,
    input  wire        de_in,
    input  wire        hsync_in,
    input  wire        vsync_in,
    output reg         pixel     = 1'b0,
    output reg         de_out    = 1'b0,
    output reg         hsync_out = 1'b1,
    output reg         vsync_out = 1'b1
);

    localparam integer COLS = 40;
    localparam integer ROWS = 24;

    // Text RAM: 6-bit character codes (char - $20), address {row, col}.
    reg [5:0] text_ram [0:2047];
    reg [7:0] font_rom [0:511];
    initial $readmemh(FONT_FILE, font_rom);

    // -----------------------------------------------------------------------
    // Terminal
    // -----------------------------------------------------------------------
    reg [5:0] cursor_col = 6'd0;
    reg [4:0] cursor_row = 5'd0;     // screen row
    reg [4:0] top_row    = 5'd0;     // text RAM row shown at the top

    reg        clearing  = 1'b1;     // whole screen
    reg        scrolling = 1'b0;     // one line
    reg [10:0] clear_addr = 11'd0;
    reg [5:0]  clear_col  = 6'd0;
    reg [4:0]  clear_row  = 5'd0;

    reg        wr_en   = 1'b0;
    reg [10:0] wr_addr = 11'd0;
    reg [5:0]  wr_data = 6'd0;

    assign busy = clearing || scrolling;

    function [4:0] wrap_row(input [5:0] r);
        wrap_row = (r >= ROWS) ? r - ROWS : r[4:0];
    endfunction

    wire [4:0] cursor_phys = wrap_row({1'b0, top_row} + {1'b0, cursor_row});

    // Character code for printable input, lower case folded to upper case.
    wire [6:0] upper = (char_in >= 7'h60) ? char_in - 7'h20 : char_in;
    wire       printable = (char_in >= 7'h20) && (char_in != 7'h7f);

    always @(posedge clk) begin
        wr_en <= 1'b0;

        if (rst || clear) begin
            clearing   <= 1'b1;
            scrolling  <= 1'b0;
            clear_addr <= 11'd0;
            cursor_col <= 6'd0;
            cursor_row <= 5'd0;
            top_row    <= 5'd0;
        end else if (clearing) begin
            wr_en      <= 1'b1;
            wr_addr    <= clear_addr;
            wr_data    <= 6'd0;
            clear_addr <= clear_addr + 11'd1;
            if (clear_addr == ROWS * 64 - 1) clearing <= 1'b0;
        end else if (scrolling) begin
            wr_en     <= 1'b1;
            wr_addr   <= {clear_row, clear_col};
            wr_data   <= 6'd0;
            clear_col <= clear_col + 6'd1;
            if (clear_col == COLS - 1) scrolling <= 1'b0;
        end else if (char_valid) begin
            if (char_in == 7'h0d || (printable && cursor_col == COLS - 1)) begin
                // Print the last character of a full line, then new line.
                if (printable) begin
                    wr_en   <= 1'b1;
                    wr_addr <= {cursor_phys, cursor_col};
                    wr_data <= upper[5:0] - 6'h20;
                end
                cursor_col <= 6'd0;
                if (cursor_row != ROWS - 1) begin
                    cursor_row <= cursor_row + 5'd1;
                end else begin
                    // Scroll: the old top row becomes the new, cleared bottom row.
                    top_row   <= wrap_row({1'b0, top_row} + 6'd1);
                    clear_row <= top_row;
                    clear_col <= 6'd0;
                    scrolling <= 1'b1;
                end
            end else if (char_in == 7'h08) begin
                if (cursor_col != 6'd0) cursor_col <= cursor_col - 6'd1;
            end else if (printable) begin
                wr_en      <= 1'b1;
                wr_addr    <= {cursor_phys, cursor_col};
                wr_data    <= upper[5:0] - 6'h20;
                cursor_col <= cursor_col + 6'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (wr_en) text_ram[wr_addr] <= wr_data;
    end

    // Cursor blink, about 2 Hz.
    reg [23:0] blink_count = 24'd0;
    always @(posedge clk) blink_count <= blink_count + 24'd1;
    wire blink_on = blink_count[23];

    // -----------------------------------------------------------------------
    // Renderer
    // -----------------------------------------------------------------------
    // Stage 0: character row and line within it. row = y / 20 via a
    // multiply (exact for y < 480).
    wire [21:0] y_scaled = y * 10'd205;
    wire [4:0]  row      = y_scaled[16:12];
    wire [4:0]  sub      = y - row * 5'd20;
    wire [5:0]  col      = x[9:4];
    wire [3:0]  xp       = x[3:0];
    wire [4:0]  phys_row = wrap_row({1'b0, top_row} + {1'b0, row});

    // Stage 1: text RAM read.
    reg [5:0] code_q   = 6'd0;
    reg [4:0] sub_1    = 5'd0;
    reg [3:0] xp_1     = 4'd0;
    reg       cursor_1 = 1'b0;
    reg       de_1 = 1'b0, hsync_1 = 1'b1, vsync_1 = 1'b1;

    always @(posedge clk) begin
        code_q   <= text_ram[{phys_row, col}];
        sub_1    <= sub;
        xp_1     <= xp;
        cursor_1 <= blink_on && !busy && row == cursor_row && col == cursor_col;
        de_1     <= de_in;
        hsync_1  <= hsync_in;
        vsync_1  <= vsync_in;
    end

    // Stage 2: font ROM read ('@' is code $20).
    wire [5:0] glyph    = cursor_1 ? 6'h20 : code_q;
    wire       in_rows  = (sub_1 >= 5'd3) && (sub_1 < 5'd17);
    wire [4:0] sub_off  = sub_1 - 5'd3;
    wire [2:0] font_row = sub_off[3:1];

    reg [7:0] bits_q    = 8'd0;
    reg       in_rows_2 = 1'b0;
    reg [3:0] xp_2      = 4'd0;
    reg       de_2 = 1'b0, hsync_2 = 1'b1, vsync_2 = 1'b1;

    always @(posedge clk) begin
        bits_q    <= font_rom[{glyph, font_row}];
        in_rows_2 <= in_rows;
        xp_2      <= xp_1;
        de_2      <= de_1;
        hsync_2   <= hsync_1;
        vsync_2   <= vsync_1;
    end

    // Stage 3: pick the pixel.
    wire       in_cols = (xp_2 >= 4'd3) && (xp_2 < 4'd13);
    wire [3:0] xp_off  = xp_2 - 4'd3;
    wire [2:0] bit_sel = 3'd4 - xp_off[3:1];

    always @(posedge clk) begin
        pixel     <= de_2 && in_rows_2 && in_cols && bits_q[bit_sel];
        de_out    <= de_2;
        hsync_out <= hsync_2;
        vsync_out <= vsync_2;
    end

endmodule
