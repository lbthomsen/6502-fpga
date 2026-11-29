// Cycle-accurate NMOS 6502.
//
// Bus model
// ---------
// addr, rw, data_out and sync describe the bus cycle in progress. They are
// combinational from internal registers, so they are stable for as long as
// ce stays low. The cycle completes on a clock edge with ce high:
//   read cycle  (rw = 1): data_in is sampled on that edge,
//   write cycle (rw = 0): memory must store data_out at addr on that edge.
// Memory must therefore present data_in for addr by the time ce is asserted.
// With synchronous block RAM this means ce may be high at most every other
// clock (the RAM is read on the clock after the address settles).
//
// Every cycle of the real chip is reproduced, including dummy reads, the
// dummy write of read-modify-write instructions, page-crossing penalty
// cycles, and the 7-cycle reset/interrupt sequences. Registers change on the
// last cycle of an instruction (the real chip finishes some of them during
// the next opcode fetch, which is not visible on the bus).
//
// rdy low stalls read cycles (write cycles complete), like the NMOS part.
// irq_n is level sensitive, nmi_n falling-edge sensitive; both are sampled
// on ce edges and polled on the second-to-last cycle of each instruction.
//
// The undocumented NMOS opcodes are implemented too: the stable ones (SLO,
// RLA, SRE, RRA, SAX, LAX, DCP, ISC, ANC, ALR, ARR, SBX, LAS, the NOPs with
// their addressing modes), the "unstable" stores SHA/SHX/SHY/TAS (value ANDed
// with the address high byte + 1, which also replaces the high byte on a page
// cross), ANE/LXA with a fixed magic constant, and JAM (the CPU locks up
// until reset).

module cpu_6502 (
    input  wire        clk,
    input  wire        rst,
    input  wire        ce,

    output reg  [15:0] addr,
    output reg  [7:0]  data_out,
    output reg         rw,
    output wire        sync,
    input  wire [7:0]  data_in,

    input  wire        rdy,
    input  wire        irq_n,
    input  wire        nmi_n,

    // Register access for debuggers and tests. load_state (independent of ce)
    // sets the registers and starts an opcode fetch at load_pc.
    input  wire        load_state,
    input  wire [15:0] load_pc,
    input  wire [7:0]  load_a,
    input  wire [7:0]  load_x,
    input  wire [7:0]  load_y,
    input  wire [7:0]  load_s,
    input  wire [7:0]  load_p,

    output wire [15:0] reg_pc,
    output wire [7:0]  reg_a,
    output wire [7:0]  reg_x,
    output wire [7:0]  reg_y,
    output wire [7:0]  reg_s,
    output wire [7:0]  reg_p
);

    // -----------------------------------------------------------------------
    // Decode tables
    // -----------------------------------------------------------------------
    localparam [4:0] M_IMP  = 5'd0,  M_IMM  = 5'd1,  M_ZP   = 5'd2,  M_ZPX  = 5'd3,
                     M_ZPY  = 5'd4,  M_ABS  = 5'd5,  M_ABX  = 5'd6,  M_ABY  = 5'd7,
                     M_IZX  = 5'd8,  M_IZY  = 5'd9,  M_REL  = 5'd10, M_JMP  = 5'd11,
                     M_JMPI = 5'd12, M_JSR  = 5'd13, M_RTS  = 5'd14, M_RTI  = 5'd15,
                     M_BRK  = 5'd16, M_PUSH = 5'd17, M_PULL = 5'd18;

    localparam [1:0] K_NONE = 2'd0, K_READ = 2'd1, K_WRITE = 2'd2, K_RMW = 2'd3;

    localparam [5:0] OP_NOP = 6'd0,  OP_ORA = 6'd1,  OP_AND = 6'd2,  OP_EOR = 6'd3,
                     OP_ADC = 6'd4,  OP_SBC = 6'd5,  OP_CMP = 6'd6,  OP_CPX = 6'd7,
                     OP_CPY = 6'd8,  OP_BIT = 6'd9,  OP_LDA = 6'd10, OP_LDX = 6'd11,
                     OP_LDY = 6'd12, OP_STA = 6'd13, OP_STX = 6'd14, OP_STY = 6'd15,
                     OP_ASL = 6'd16, OP_ROL = 6'd17, OP_LSR = 6'd18, OP_ROR = 6'd19,
                     OP_INC = 6'd20, OP_DEC = 6'd21, OP_TAX = 6'd22, OP_TXA = 6'd23,
                     OP_TAY = 6'd24, OP_TYA = 6'd25, OP_TSX = 6'd26, OP_TXS = 6'd27,
                     OP_INX = 6'd28, OP_INY = 6'd29, OP_DEX = 6'd30, OP_DEY = 6'd31,
                     OP_CLC = 6'd32, OP_SEC = 6'd33, OP_CLI = 6'd34, OP_SEI = 6'd35,
                     OP_CLV = 6'd36, OP_CLD = 6'd37, OP_SED = 6'd38, OP_PHA = 6'd39,
                     OP_PHP = 6'd40, OP_PLA = 6'd41, OP_PLP = 6'd42,
                     // undocumented
                     OP_SLO = 6'd43, OP_RLA = 6'd44, OP_SRE = 6'd45, OP_RRA = 6'd46,
                     OP_SAX = 6'd47, OP_LAX = 6'd48, OP_DCP = 6'd49, OP_ISC = 6'd50,
                     OP_ANC = 6'd51, OP_ALR = 6'd52, OP_ARR = 6'd53, OP_ANE = 6'd54,
                     OP_LXA = 6'd55, OP_SBX = 6'd56, OP_SHA = 6'd57, OP_SHX = 6'd58,
                     OP_SHY = 6'd59, OP_TAS = 6'd60, OP_LAS = 6'd61, OP_JAM = 6'd62;

    // ANE and LXA OR the accumulator with a chip-dependent constant.
    localparam [7:0] MAGIC = 8'hee;

    // Instruction phases. Address calculation runs in PH_ADDR (step counter t);
    // the remaining phases all access the effective address ea.
    localparam [1:0] PH_ADDR = 2'd0, PH_DATA = 2'd1, PH_RMW_DUMMY = 2'd2, PH_RMW_WRITE = 2'd3;

    // -----------------------------------------------------------------------
    // Registers
    // -----------------------------------------------------------------------
    reg [15:0] pc = 16'd0;
    reg [7:0]  a = 8'd0, x = 8'd0, y = 8'd0, s = 8'd0;
    reg        flag_n = 1'b0, flag_v = 1'b0, flag_d = 1'b0, flag_i = 1'b1, flag_z = 1'b0, flag_c = 1'b0;

    reg [7:0]  ir = 8'd0;
    reg [2:0]  t = 3'd0;
    reg [1:0]  phase = PH_ADDR;
    reg [15:0] ea = 16'd0;           // effective address / pointer
    reg [7:0]  tmp = 8'd0;           // operand, RMW data, address low byte
    reg        crossed = 1'b0;       // index or branch crossed a page
    reg [7:0]  base_hi = 8'd0;       // high byte before indexing (SHA/SHX/SHY/TAS)
    reg [15:0] vector = 16'hfffe;

    reg        take_int  = 1'b1;     // replace the next opcode with an interrupt
    reg        is_int    = 1'b0;     // current BRK sequence is IRQ/NMI/reset
    reg        is_reset  = 1'b1;
    reg        int_poll  = 1'b0;     // interrupt request seen on the previous cycle
    reg        nmi_prev  = 1'b1;
    reg        nmi_pending = 1'b0;

    wire [7:0] p_reg = {flag_n, flag_v, 1'b1, 1'b1, flag_d, flag_i, flag_z, flag_c};

    assign reg_pc = pc;
    assign reg_a  = a;
    assign reg_x  = x;
    assign reg_y  = y;
    assign reg_s  = s;
    assign reg_p  = p_reg;
    assign sync   = (t == 3'd0);

    // -----------------------------------------------------------------------
    // Opcode decode
    // -----------------------------------------------------------------------
    reg [4:0] mode;
    reg [1:0] kind;
    reg [5:0] op;

    always @(*) begin
        mode = M_IMP;
        kind = K_NONE;
        op   = OP_NOP;

        if (ir[1:0] == 2'b01) begin
            // ALU group: aaa = operation, bbb = addressing mode.
            case (ir[4:2])
                3'd0: mode = M_IZX;
                3'd1: mode = M_ZP;
                3'd2: mode = M_IMM;
                3'd3: mode = M_ABS;
                3'd4: mode = M_IZY;
                3'd5: mode = M_ZPX;
                3'd6: mode = M_ABY;
                default: mode = M_ABX;
            endcase
            case (ir[7:5])
                3'd0: op = OP_ORA;
                3'd1: op = OP_AND;
                3'd2: op = OP_EOR;
                3'd3: op = OP_ADC;
                3'd4: op = OP_STA;
                3'd5: op = OP_LDA;
                3'd6: op = OP_CMP;
                default: op = OP_SBC;
            endcase
            kind = (ir[7:5] == 3'd4) ? K_WRITE : K_READ;
            if (ir == 8'h89) begin       // undocumented NOP #imm
                kind = K_READ;
                op   = OP_NOP;
            end
        end else if (ir[1:0] == 2'b11) begin
            // Undocumented: an ALU-group op combined with the matching
            // shift/increment group op, using the ALU group's addressing.
            case (ir[4:2])
                3'd0: mode = M_IZX;
                3'd1: mode = M_ZP;
                3'd2: mode = M_IMM;
                3'd3: mode = M_ABS;
                3'd4: mode = M_IZY;
                3'd5: mode = (ir[7:6] == 2'b10) ? M_ZPY : M_ZPX;
                3'd6: mode = M_ABY;
                default: mode = (ir[7:6] == 2'b10) ? M_ABY : M_ABX;
            endcase
            case (ir[7:5])
                3'd0: begin kind = K_RMW;   op = OP_SLO; end
                3'd1: begin kind = K_RMW;   op = OP_RLA; end
                3'd2: begin kind = K_RMW;   op = OP_SRE; end
                3'd3: begin kind = K_RMW;   op = OP_RRA; end
                3'd4: begin kind = K_WRITE; op = OP_SAX; end
                3'd5: begin kind = K_READ;  op = OP_LAX; end
                3'd6: begin kind = K_RMW;   op = OP_DCP; end
                default: begin kind = K_RMW; op = OP_ISC; end
            endcase
            if (ir[4:2] == 3'd2) begin
                kind = K_READ;
                case (ir[7:5])
                    3'd0, 3'd1: op = OP_ANC;
                    3'd2:    op = OP_ALR;
                    3'd3:    op = OP_ARR;
                    3'd4:    op = OP_ANE;
                    3'd5:    op = OP_LXA;
                    3'd6:    op = OP_SBX;
                    default: op = OP_SBC;
                endcase
            end
            case (ir)
                8'h93, 8'h9f: op = OP_SHA;
                8'h9b:        op = OP_TAS;
                8'hbb:        op = OP_LAS;
                default: ;
            endcase
        end else begin
            case (ir)
                8'h00: mode = M_BRK;
                8'h20: mode = M_JSR;
                8'h40: mode = M_RTI;
                8'h60: mode = M_RTS;
                8'h4c: mode = M_JMP;
                8'h6c: mode = M_JMPI;
                8'h08: begin mode = M_PUSH; op = OP_PHP; end
                8'h48: begin mode = M_PUSH; op = OP_PHA; end
                8'h28: begin mode = M_PULL; op = OP_PLP; end
                8'h68: begin mode = M_PULL; op = OP_PLA; end
                8'h10, 8'h30, 8'h50, 8'h70,
                8'h90, 8'hb0, 8'hd0, 8'hf0: mode = M_REL;

                8'h18: op = OP_CLC;
                8'h38: op = OP_SEC;
                8'h58: op = OP_CLI;
                8'h78: op = OP_SEI;
                8'hb8: op = OP_CLV;
                8'hd8: op = OP_CLD;
                8'hf8: op = OP_SED;
                8'h88: op = OP_DEY;
                8'ha8: op = OP_TAY;
                8'hc8: op = OP_INY;
                8'he8: op = OP_INX;
                8'h98: op = OP_TYA;
                8'h8a: op = OP_TXA;
                8'h9a: op = OP_TXS;
                8'haa: op = OP_TAX;
                8'hba: op = OP_TSX;
                8'hca: op = OP_DEX;
                8'h0a: op = OP_ASL;
                8'h2a: op = OP_ROL;
                8'h4a: op = OP_LSR;
                8'h6a: op = OP_ROR;

                8'h24: begin mode = M_ZP;  kind = K_READ; op = OP_BIT; end
                8'h2c: begin mode = M_ABS; kind = K_READ; op = OP_BIT; end

                8'ha0: begin mode = M_IMM; kind = K_READ; op = OP_LDY; end
                8'ha4: begin mode = M_ZP;  kind = K_READ; op = OP_LDY; end
                8'hac: begin mode = M_ABS; kind = K_READ; op = OP_LDY; end
                8'hb4: begin mode = M_ZPX; kind = K_READ; op = OP_LDY; end
                8'hbc: begin mode = M_ABX; kind = K_READ; op = OP_LDY; end

                8'ha2: begin mode = M_IMM; kind = K_READ; op = OP_LDX; end
                8'ha6: begin mode = M_ZP;  kind = K_READ; op = OP_LDX; end
                8'hae: begin mode = M_ABS; kind = K_READ; op = OP_LDX; end
                8'hb6: begin mode = M_ZPY; kind = K_READ; op = OP_LDX; end
                8'hbe: begin mode = M_ABY; kind = K_READ; op = OP_LDX; end

                8'hc0: begin mode = M_IMM; kind = K_READ; op = OP_CPY; end
                8'hc4: begin mode = M_ZP;  kind = K_READ; op = OP_CPY; end
                8'hcc: begin mode = M_ABS; kind = K_READ; op = OP_CPY; end
                8'he0: begin mode = M_IMM; kind = K_READ; op = OP_CPX; end
                8'he4: begin mode = M_ZP;  kind = K_READ; op = OP_CPX; end
                8'hec: begin mode = M_ABS; kind = K_READ; op = OP_CPX; end

                8'h84: begin mode = M_ZP;  kind = K_WRITE; op = OP_STY; end
                8'h8c: begin mode = M_ABS; kind = K_WRITE; op = OP_STY; end
                8'h94: begin mode = M_ZPX; kind = K_WRITE; op = OP_STY; end
                8'h86: begin mode = M_ZP;  kind = K_WRITE; op = OP_STX; end
                8'h8e: begin mode = M_ABS; kind = K_WRITE; op = OP_STX; end
                8'h96: begin mode = M_ZPY; kind = K_WRITE; op = OP_STX; end

                8'h06: begin mode = M_ZP;  kind = K_RMW; op = OP_ASL; end
                8'h0e: begin mode = M_ABS; kind = K_RMW; op = OP_ASL; end
                8'h16: begin mode = M_ZPX; kind = K_RMW; op = OP_ASL; end
                8'h1e: begin mode = M_ABX; kind = K_RMW; op = OP_ASL; end
                8'h26: begin mode = M_ZP;  kind = K_RMW; op = OP_ROL; end
                8'h2e: begin mode = M_ABS; kind = K_RMW; op = OP_ROL; end
                8'h36: begin mode = M_ZPX; kind = K_RMW; op = OP_ROL; end
                8'h3e: begin mode = M_ABX; kind = K_RMW; op = OP_ROL; end
                8'h46: begin mode = M_ZP;  kind = K_RMW; op = OP_LSR; end
                8'h4e: begin mode = M_ABS; kind = K_RMW; op = OP_LSR; end
                8'h56: begin mode = M_ZPX; kind = K_RMW; op = OP_LSR; end
                8'h5e: begin mode = M_ABX; kind = K_RMW; op = OP_LSR; end
                8'h66: begin mode = M_ZP;  kind = K_RMW; op = OP_ROR; end
                8'h6e: begin mode = M_ABS; kind = K_RMW; op = OP_ROR; end
                8'h76: begin mode = M_ZPX; kind = K_RMW; op = OP_ROR; end
                8'h7e: begin mode = M_ABX; kind = K_RMW; op = OP_ROR; end
                8'hc6: begin mode = M_ZP;  kind = K_RMW; op = OP_DEC; end
                8'hce: begin mode = M_ABS; kind = K_RMW; op = OP_DEC; end
                8'hd6: begin mode = M_ZPX; kind = K_RMW; op = OP_DEC; end
                8'hde: begin mode = M_ABX; kind = K_RMW; op = OP_DEC; end
                8'he6: begin mode = M_ZP;  kind = K_RMW; op = OP_INC; end
                8'hee: begin mode = M_ABS; kind = K_RMW; op = OP_INC; end
                8'hf6: begin mode = M_ZPX; kind = K_RMW; op = OP_INC; end
                8'hfe: begin mode = M_ABX; kind = K_RMW; op = OP_INC; end

                // Undocumented NOPs with addressing modes (they still read).
                8'h80, 8'h82, 8'hc2, 8'he2:
                    begin mode = M_IMM; kind = K_READ; end
                8'h04, 8'h44, 8'h64:
                    begin mode = M_ZP;  kind = K_READ; end
                8'h14, 8'h34, 8'h54, 8'h74, 8'hd4, 8'hf4:
                    begin mode = M_ZPX; kind = K_READ; end
                8'h0c:
                    begin mode = M_ABS; kind = K_READ; end
                8'h1c, 8'h3c, 8'h5c, 8'h7c, 8'hdc, 8'hfc:
                    begin mode = M_ABX; kind = K_READ; end

                // Undocumented stores.
                8'h9c: begin mode = M_ABX; kind = K_WRITE; op = OP_SHY; end
                8'h9e: begin mode = M_ABY; kind = K_WRITE; op = OP_SHX; end

                // JAM.
                8'h02, 8'h12, 8'h22, 8'h32, 8'h42, 8'h52,
                8'h62, 8'h72, 8'h92, 8'hb2, 8'hd2, 8'hf2:
                    op = OP_JAM;

                default: ;                   // implied NOPs (1A, 3A, ...)
            endcase
        end
    end

    wire [7:0] index = (mode == M_ZPY || mode == M_ABY || mode == M_IZY) ? y : x;

    // Branch condition: ir[7:6] selects N/V/C/Z, ir[5] is the value to match.
    reg branch_flag;
    always @(*) begin
        case (ir[7:6])
            2'd0: branch_flag = flag_n;
            2'd1: branch_flag = flag_v;
            2'd2: branch_flag = flag_c;
            default: branch_flag = flag_z;
        endcase
    end
    wire branch_taken = (branch_flag == ir[5]);

    // -----------------------------------------------------------------------
    // ALU
    // -----------------------------------------------------------------------

    // ADC: returns {n, v, z, c, result}. Decimal mode follows the NMOS part,
    // including its N/V/Z behaviour (Bruce Clark's description).
    // Decimal mode works nibble by nibble: the low nibble is adjusted first,
    // its carry feeds the high nibble, and N and V come from the high nibble
    // before its own adjustment (as on the NMOS part). Z is always binary.
    function [11:0] alu_adc(input [7:0] a_in, input [7:0] b_in, input c_in, input d_in);
        reg [8:0] bin;
        reg [4:0] lo, hi;
        reg [3:0] lo_nib, hi_nib;
        reg       lo_carry;
        reg [7:0] res;
        reg n, v, z, c;
        begin
            bin = {1'b0, a_in} + {1'b0, b_in} + {8'd0, c_in};
            z   = (bin[7:0] == 8'd0);
            if (!d_in) begin
                res = bin[7:0];
                c   = bin[8];
                n   = res[7];
                v   = (~(a_in[7] ^ b_in[7])) & (a_in[7] ^ res[7]);
            end else begin
                lo       = {1'b0, a_in[3:0]} + {1'b0, b_in[3:0]} + {4'd0, c_in};
                lo_carry = (lo >= 5'd10);
                lo_nib   = lo_carry ? lo[3:0] + 4'd6 : lo[3:0];
                hi       = {1'b0, a_in[7:4]} + {1'b0, b_in[7:4]} + {4'd0, lo_carry};
                n        = hi[3];
                v        = (a_in[7] == b_in[7]) && (hi[3] != a_in[7]);
                c        = (hi >= 5'd10);
                hi_nib   = c ? hi[3:0] + 4'd6 : hi[3:0];
                res      = {hi_nib, lo_nib};
            end
            alu_adc = {n, v, z, c, res};
        end
    endfunction

    // SBC: returns {n, v, z, c, result}. On the NMOS part all flags come from
    // the binary subtraction; only the result is decimal adjusted.
    function [11:0] alu_sbc(input [7:0] a_in, input [7:0] b_in, input c_in, input d_in);
        reg [8:0] bin;
        reg [4:0] lo, hi;
        reg [3:0] lo_nib, hi_nib;
        reg [7:0] res;
        reg n, v, z, c;
        begin
            bin = {1'b0, a_in} + {1'b0, ~b_in} + {8'd0, c_in};
            res = bin[7:0];
            c   = bin[8];
            n   = res[7];
            z   = (res == 8'd0);
            v   = (a_in[7] ^ b_in[7]) & (a_in[7] ^ res[7]);
            if (d_in) begin
                lo     = {1'b0, a_in[3:0]} - {1'b0, b_in[3:0]} - {4'd0, !c_in};
                lo_nib = lo[4] ? lo[3:0] - 4'd6 : lo[3:0];
                hi     = {1'b0, a_in[7:4]} - {1'b0, b_in[7:4]} - {4'd0, lo[4]};
                hi_nib = hi[4] ? hi[3:0] - 4'd6 : hi[3:0];
                res    = {hi_nib, lo_nib};
            end
            alu_sbc = {n, v, z, c, res};
        end
    endfunction

    // Shifts and increments shared by accumulator and memory forms
    // (including the undocumented combinations): returns {c, result}.
    function [8:0] alu_shift(input [5:0] op_in, input [7:0] val, input c_in);
        begin
            case (op_in)
                OP_ASL, OP_SLO: alu_shift = {val[7], val[6:0], 1'b0};
                OP_ROL, OP_RLA: alu_shift = {val[7], val[6:0], c_in};
                OP_LSR, OP_SRE: alu_shift = {val[0], 1'b0, val[7:1]};
                OP_ROR, OP_RRA: alu_shift = {val[0], c_in, val[7:1]};
                OP_INC, OP_ISC: alu_shift = {c_in, val + 8'd1};
                OP_DEC, OP_DCP: alu_shift = {c_in, val - 8'd1};
                default:        alu_shift = {c_in, val};
            endcase
        end
    endfunction

    // Second operation of the undocumented read-modify-write combinations,
    // applied to the value written back.
    function [5:0] rmw_second(input [5:0] op_in);
        begin
            case (op_in)
                OP_SLO:  rmw_second = OP_ORA;
                OP_RLA:  rmw_second = OP_AND;
                OP_SRE:  rmw_second = OP_EOR;
                OP_RRA:  rmw_second = OP_ADC;
                OP_DCP:  rmw_second = OP_CMP;
                OP_ISC:  rmw_second = OP_SBC;
                default: rmw_second = OP_NOP;
            endcase
        end
    endfunction

    // Result of executing alu_op on operand alu_in: data_in for read
    // instructions, registers for implied ones, and the written-back value for
    // the second half of undocumented read-modify-write instructions.
    // Applied on the instruction's last cycle.
    wire       rmw_combo = (phase == PH_RMW_WRITE);
    wire [5:0] alu_op    = rmw_combo ? rmw_second(op) : op;
    wire [7:0] alu_in    = rmw_combo ? tmp : data_in;

    reg [7:0] ex_a, ex_x, ex_y, ex_s;
    reg       ex_n, ex_v, ex_d, ex_i, ex_z, ex_c;
    reg [11:0] arith;
    reg [8:0]  cmp;
    reg [8:0]  shifted;
    reg [7:0]  anded;
    reg [4:0]  arr_lo, arr_hi;

    always @(*) begin
        ex_a = a;  ex_x = x;  ex_y = y;  ex_s = s;
        ex_n = flag_n; ex_v = flag_v; ex_d = flag_d; ex_i = flag_i; ex_z = flag_z; ex_c = flag_c;
        arith   = 12'd0;
        cmp     = 9'd0;
        shifted = alu_shift(alu_op, a, flag_c);
        anded   = a & alu_in;
        arr_lo  = 5'd0;
        arr_hi  = 5'd0;

        case (alu_op)
            OP_ORA: begin ex_a = a | alu_in; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_AND: begin ex_a = a & alu_in; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_EOR: begin ex_a = a ^ alu_in; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_ADC: begin
                arith = alu_adc(a, alu_in, flag_c, flag_d);
                {ex_n, ex_v, ex_z, ex_c, ex_a} = arith;
            end
            OP_SBC: begin
                arith = alu_sbc(a, alu_in, flag_c, flag_d);
                {ex_n, ex_v, ex_z, ex_c, ex_a} = arith;
            end
            OP_CMP, OP_CPX, OP_CPY: begin
                cmp  = {1'b0, (alu_op == OP_CMP) ? a : (alu_op == OP_CPX) ? x : y} - {1'b0, alu_in};
                ex_c = !cmp[8];
                ex_n = cmp[7];
                ex_z = (cmp[7:0] == 0);
            end
            OP_BIT: begin ex_n = alu_in[7]; ex_v = alu_in[6]; ex_z = ((a & alu_in) == 0); end
            OP_LDA: begin ex_a = alu_in; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_LDX: begin ex_x = alu_in; ex_n = ex_x[7]; ex_z = (ex_x == 0); end
            OP_LDY: begin ex_y = alu_in; ex_n = ex_y[7]; ex_z = (ex_y == 0); end
            OP_ASL, OP_ROL, OP_LSR, OP_ROR: begin
                {ex_c, ex_a} = shifted;
                ex_n = ex_a[7];
                ex_z = (ex_a == 0);
            end
            OP_TAX: begin ex_x = a; ex_n = ex_x[7]; ex_z = (ex_x == 0); end
            OP_TXA: begin ex_a = x; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_TAY: begin ex_y = a; ex_n = ex_y[7]; ex_z = (ex_y == 0); end
            OP_TYA: begin ex_a = y; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_TSX: begin ex_x = s; ex_n = ex_x[7]; ex_z = (ex_x == 0); end
            OP_TXS: begin ex_s = x; end
            OP_INX: begin ex_x = x + 8'd1; ex_n = ex_x[7]; ex_z = (ex_x == 0); end
            OP_INY: begin ex_y = y + 8'd1; ex_n = ex_y[7]; ex_z = (ex_y == 0); end
            OP_DEX: begin ex_x = x - 8'd1; ex_n = ex_x[7]; ex_z = (ex_x == 0); end
            OP_DEY: begin ex_y = y - 8'd1; ex_n = ex_y[7]; ex_z = (ex_y == 0); end
            OP_CLC: ex_c = 1'b0;
            OP_SEC: ex_c = 1'b1;
            OP_CLI: ex_i = 1'b0;
            OP_SEI: ex_i = 1'b1;
            OP_CLV: ex_v = 1'b0;
            OP_CLD: ex_d = 1'b0;
            OP_SED: ex_d = 1'b1;

            // ---- undocumented ----
            OP_LAX: begin ex_a = alu_in; ex_x = alu_in; ex_n = alu_in[7]; ex_z = (alu_in == 0); end
            OP_LAS: begin
                ex_a = alu_in & s; ex_x = ex_a; ex_s = ex_a;
                ex_n = ex_a[7]; ex_z = (ex_a == 0);
            end
            OP_ANC: begin ex_a = anded; ex_n = anded[7]; ex_z = (anded == 0); ex_c = anded[7]; end
            OP_ALR: begin
                ex_a = {1'b0, anded[7:1]}; ex_c = anded[0];
                ex_n = 1'b0; ex_z = (ex_a == 0);
            end
            OP_ARR: begin
                ex_a = {flag_c, anded[7:1]};
                ex_n = flag_c;
                ex_z = (ex_a == 0);
                if (!flag_d) begin
                    ex_c = ex_a[6];
                    ex_v = ex_a[6] ^ ex_a[5];
                end else begin
                    // NMOS decimal mode: BCD-adjust the rotated value.
                    ex_v   = anded[6] ^ ex_a[6];
                    arr_lo = {1'b0, anded[3:0]} + {4'd0, anded[0]};
                    arr_hi = {1'b0, anded[7:4]} + {4'd0, anded[4]};
                    if (arr_lo > 5'd5) ex_a = {ex_a[7:4], ex_a[3:0] + 4'd6};
                    ex_c = (arr_hi > 5'd5);
                    if (ex_c) ex_a = ex_a + 8'h60;
                end
            end
            OP_ANE: begin ex_a = (a | MAGIC) & x & alu_in; ex_n = ex_a[7]; ex_z = (ex_a == 0); end
            OP_LXA: begin
                ex_a = (a | MAGIC) & alu_in; ex_x = ex_a;
                ex_n = ex_a[7]; ex_z = (ex_a == 0);
            end
            OP_SBX: begin
                cmp  = {1'b0, a & x} - {1'b0, alu_in};
                ex_x = cmp[7:0];
                ex_c = !cmp[8];
                ex_n = cmp[7];
                ex_z = (cmp[7:0] == 0);
            end
            default: ;
        endcase
    end

    // Read-modify-write result, computed from the value read into tmp.
    wire [8:0] rmw = alu_shift(op, tmp, flag_c);

    // -----------------------------------------------------------------------
    // Bus outputs (combinational from state)
    // -----------------------------------------------------------------------
    wire [15:0] stack_addr = {8'h01, s};

    // SHA/SHX/SHY/TAS store a register ANDed with (base high byte + 1).
    wire       unstable_store = (op == OP_SHA || op == OP_SHX || op == OP_SHY || op == OP_TAS);
    reg  [7:0] unstable_reg;
    always @(*) begin
        case (op)
            OP_SHX:  unstable_reg = x;
            OP_SHY:  unstable_reg = y;
            default: unstable_reg = a & x;          // SHA, and TAS (via S = A & X)
        endcase
    end
    wire [7:0] unstable_value = unstable_reg & (base_hi + 8'd1);
    wire        index_crossed = crossed;

    // In ABX/ABY (t3) and IZY (t4) a read that did not cross a page is the
    // data cycle itself; otherwise it is a dummy read and the data follows.
    wire indexed_fast = (kind == K_READ) && !index_crossed &&
                        (((mode == M_ABX || mode == M_ABY) && t == 3'd3) ||
                         (mode == M_IZY && t == 3'd4));

    wire data_cycle = (t != 3'd0) &&
                      ((phase == PH_DATA) || (phase == PH_ADDR && (indexed_fast || (mode == M_IMM && t == 3'd1))));

    always @(*) begin
        addr     = ea;
        rw       = 1'b1;
        data_out = 8'd0;

        if (t == 3'd0) begin
            addr = pc;
        end else if (phase == PH_DATA) begin
            addr = ea;
            rw   = (kind != K_WRITE);
            case (op)
                OP_STA:  data_out = a;
                OP_STX:  data_out = x;
                OP_STY:  data_out = y;
                OP_SAX:  data_out = a & x;
                default: data_out = unstable_value;      // SHA, SHX, SHY, TAS
            endcase
            // The unstable stores put their value on the high address lines
            // when the index crossed a page.
            if (unstable_store && crossed) addr = {unstable_value, ea[7:0]};
        end else if (phase != PH_ADDR) begin
            addr     = ea;
            rw       = 1'b0;
            data_out = tmp;
        end else if (t == 3'd1) begin
            addr = pc;
        end else begin
            case (mode)
                // JAM: reads $FFFF, $FFFE, $FFFE, then $FFFF until reset.
                M_IMP: addr = (t == 3'd3 || t == 3'd4) ? 16'hfffe : 16'hffff;
                M_ZPX, M_ZPY: addr = ea;
                M_ABS, M_ABX, M_ABY, M_REL, M_JMP:
                    addr = (t == 3'd3) ? ea : pc;
                M_IZX: addr = (t == 3'd4) ? {8'h00, ea[7:0] + 8'd1} : ea;
                M_IZY: addr = (t == 3'd3) ? {8'h00, ea[7:0] + 8'd1} : ea;
                M_JMPI: addr = (t == 3'd2) ? pc : (t == 3'd3) ? ea : {ea[15:8], ea[7:0] + 8'd1};
                M_JSR: begin
                    addr = (t == 3'd5) ? pc : stack_addr;
                    rw   = !(t == 3'd3 || t == 3'd4);
                    data_out = (t == 3'd3) ? pc[15:8] : pc[7:0];
                end
                M_RTS: addr = (t == 3'd5) ? pc : stack_addr;
                M_RTI, M_PULL: addr = stack_addr;
                M_PUSH: begin
                    addr     = stack_addr;
                    rw       = 1'b0;
                    data_out = (op == OP_PHA) ? a : (p_reg | 8'h30);
                end
                M_BRK: begin
                    if (t <= 3'd4) begin
                        addr = stack_addr;
                        rw   = is_reset;
                        case (t)
                            3'd2:    data_out = pc[15:8];
                            3'd3:    data_out = pc[7:0];
                            default: data_out = {flag_n, flag_v, 1'b1, !is_int, flag_d, flag_i, flag_z, flag_c};
                        endcase
                    end else begin
                        addr = {vector[15:1], (t == 3'd6)};
                    end
                end
                default: addr = ea;
            endcase
        end

        // REL t3 shows the un-fixed PC: pc already holds the new low byte.
        if (t != 3'd0 && phase == PH_ADDR && mode == M_REL && t >= 3'd2) addr = pc;
        // ABX/ABY/IZY dummy reads and fast data cycles use ea.
        if (t != 3'd0 && phase == PH_ADDR && (mode == M_ABX || mode == M_ABY) && t == 3'd3) addr = ea;
    end

    // -----------------------------------------------------------------------
    // Sequencer
    // -----------------------------------------------------------------------
    wire step = ce && (rdy || !rw);

    wire nmi_edge         = nmi_prev && !nmi_n;
    wire nmi_pending_next = nmi_pending || nmi_edge;

    // Sum used for index addition with page-cross detection.
    wire [8:0] ea_lo_plus_index = {1'b0, ea[7:0]} + {1'b0, index};
    wire [8:0] tmp_plus_y       = {1'b0, tmp} + {1'b0, y};
    wire [15:0] branch_target   = pc + {{8{tmp[7]}}, tmp};

    always @(posedge clk) begin
        if (rst) begin
            t           <= 3'd0;
            phase       <= PH_ADDR;
            take_int    <= 1'b1;
            is_reset    <= 1'b1;
            is_int      <= 1'b1;
            int_poll    <= 1'b0;
            nmi_pending <= 1'b0;
            nmi_prev    <= 1'b1;
            s           <= 8'h00;
            flag_i      <= 1'b1;
        end else if (load_state) begin
            pc       <= load_pc;
            a        <= load_a;
            x        <= load_x;
            y        <= load_y;
            s        <= load_s;
            {flag_n, flag_v} <= load_p[7:6];
            {flag_d, flag_i, flag_z, flag_c} <= load_p[3:0];
            t        <= 3'd0;
            phase    <= PH_ADDR;
            take_int <= 1'b0;
            is_reset <= 1'b0;
            is_int   <= 1'b0;
            int_poll <= 1'b0;
        end else if (step) begin
            // Interrupt sampling.
            nmi_prev    <= nmi_n;
            nmi_pending <= nmi_pending_next;
            int_poll    <= nmi_pending_next || (!irq_n && !flag_i);

            if (t == 3'd0) begin
                // ---- Opcode fetch ------------------------------------------
                if (take_int) begin
                    ir     <= 8'h00;
                    is_int <= 1'b1;
                end else begin
                    ir     <= data_in;
                    is_int <= 1'b0;
                    pc     <= pc + 16'd1;
                end
                take_int <= 1'b0;
                t        <= 3'd1;
                phase    <= PH_ADDR;

            end else if (data_cycle) begin
                // ---- Access to the effective address -----------------------
                if (mode == M_IMM) pc <= pc + 16'd1;
                case (kind)
                    K_READ: begin
                        a <= ex_a;  x <= ex_x;  y <= ex_y;  s <= ex_s;
                        flag_n <= ex_n; flag_v <= ex_v; flag_z <= ex_z; flag_c <= ex_c;
                        t <= 3'd0;
                        take_int <= int_poll;
                    end
                    K_RMW: begin
                        tmp   <= data_in;
                        phase <= PH_RMW_DUMMY;
                    end
                    default: begin               // write
                        if (op == OP_TAS) s <= a & x;
                        t <= 3'd0;
                        take_int <= int_poll;
                    end
                endcase

            end else if (phase == PH_RMW_DUMMY) begin
                tmp    <= rmw[7:0];
                flag_c <= rmw[8];
                flag_n <= rmw[7];
                flag_z <= (rmw[7:0] == 8'd0);
                phase  <= PH_RMW_WRITE;

            end else if (phase == PH_RMW_WRITE) begin
                // Undocumented combinations apply their second operation
                // (a no-op for the documented read-modify-write instructions).
                a <= ex_a;
                flag_n <= ex_n; flag_v <= ex_v; flag_z <= ex_z; flag_c <= ex_c;
                t <= 3'd0;
                take_int <= int_poll;

            end else begin
                // ---- Address calculation and control flow --------------------
                t <= t + 3'd1;
                case (mode)
                    M_IMP: if (op == OP_JAM) begin
                        if (t == 3'd5) t <= 3'd5;            // locked until reset
                    end else begin
                        a <= ex_a;  x <= ex_x;  y <= ex_y;  s <= ex_s;
                        flag_n <= ex_n; flag_v <= ex_v; flag_d <= ex_d;
                        flag_i <= ex_i; flag_z <= ex_z; flag_c <= ex_c;
                        t <= 3'd0;
                        take_int <= int_poll;
                    end

                    M_ZP: begin
                        ea    <= {8'h00, data_in};
                        pc    <= pc + 16'd1;
                        phase <= PH_DATA;
                    end

                    M_ZPX, M_ZPY: begin
                        if (t == 3'd1) begin
                            ea <= {8'h00, data_in};
                            pc <= pc + 16'd1;
                        end else begin
                            ea[7:0] <= ea_lo_plus_index[7:0];
                            phase   <= PH_DATA;
                        end
                    end

                    M_ABS: begin
                        pc <= pc + 16'd1;
                        if (t == 3'd1) begin
                            ea[7:0] <= data_in;
                        end else begin
                            ea[15:8] <= data_in;
                            phase    <= PH_DATA;
                        end
                    end

                    M_ABX, M_ABY: begin
                        case (t)
                            3'd1: begin
                                ea[7:0] <= data_in;
                                pc      <= pc + 16'd1;
                            end
                            3'd2: begin
                                ea[15:8] <= data_in;
                                base_hi  <= data_in;
                                {crossed, ea[7:0]} <= ea_lo_plus_index;
                                pc       <= pc + 16'd1;
                            end
                            default: begin       // dummy read at un-fixed address
                                ea[15:8] <= ea[15:8] + {7'd0, crossed};
                                phase    <= PH_DATA;
                            end
                        endcase
                    end

                    M_IZX: begin
                        case (t)
                            3'd1: begin
                                ea <= {8'h00, data_in};
                                pc <= pc + 16'd1;
                            end
                            3'd2: ea[7:0] <= ea_lo_plus_index[7:0];
                            3'd3: tmp <= data_in;
                            default: begin
                                ea    <= {data_in, tmp};
                                phase <= PH_DATA;
                            end
                        endcase
                    end

                    M_IZY: begin
                        case (t)
                            3'd1: begin
                                ea <= {8'h00, data_in};
                                pc <= pc + 16'd1;
                            end
                            3'd2: tmp <= data_in;
                            3'd3: begin
                                ea[15:8] <= data_in;
                                base_hi  <= data_in;
                                {crossed, ea[7:0]} <= tmp_plus_y;
                            end
                            default: begin
                                ea[15:8] <= ea[15:8] + {7'd0, crossed};
                                phase    <= PH_DATA;
                            end
                        endcase
                    end

                    M_REL: begin
                        case (t)
                            3'd1: begin
                                tmp <= data_in;
                                pc  <= pc + 16'd1;
                                if (!branch_taken) begin
                                    t <= 3'd0;
                                    take_int <= int_poll;
                                end
                            end
                            3'd2: begin
                                pc[7:0]  <= branch_target[7:0];
                                ea[15:8] <= branch_target[15:8];
                                if (branch_target[15:8] == pc[15:8]) begin
                                    t <= 3'd0;
                                    take_int <= int_poll;
                                end
                            end
                            default: begin
                                pc[15:8] <= ea[15:8];
                                t <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_JMP: begin
                        if (t == 3'd1) begin
                            tmp <= data_in;
                            pc  <= pc + 16'd1;
                        end else begin
                            pc <= {data_in, tmp};
                            t  <= 3'd0;
                            take_int <= int_poll;
                        end
                    end

                    M_JMPI: begin
                        case (t)
                            3'd1: begin
                                ea[7:0] <= data_in;
                                pc      <= pc + 16'd1;
                            end
                            3'd2: begin
                                ea[15:8] <= data_in;
                                pc       <= pc + 16'd1;
                            end
                            3'd3: tmp <= data_in;
                            default: begin
                                pc <= {data_in, tmp};
                                t  <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_JSR: begin
                        case (t)
                            3'd1: begin
                                tmp <= data_in;
                                pc  <= pc + 16'd1;
                            end
                            3'd2: ;                  // dummy stack read
                            3'd3, 3'd4: s <= s - 8'd1;
                            default: begin
                                pc <= {data_in, tmp};
                                t  <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_RTS: begin
                        case (t)
                            3'd1: ;
                            3'd2: s <= s + 8'd1;
                            3'd3: begin
                                pc[7:0] <= data_in;
                                s       <= s + 8'd1;
                            end
                            3'd4: pc[15:8] <= data_in;
                            default: begin
                                pc <= pc + 16'd1;
                                t  <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_RTI: begin
                        case (t)
                            3'd1: ;
                            3'd2: s <= s + 8'd1;
                            3'd3: begin
                                {flag_n, flag_v} <= data_in[7:6];
                                {flag_d, flag_i, flag_z, flag_c} <= data_in[3:0];
                                s <= s + 8'd1;
                            end
                            3'd4: begin
                                pc[7:0] <= data_in;
                                s       <= s + 8'd1;
                            end
                            default: begin
                                pc[15:8] <= data_in;
                                t <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_PUSH: begin
                        if (t == 3'd2) begin
                            s <= s - 8'd1;
                            t <= 3'd0;
                            take_int <= int_poll;
                        end
                    end

                    M_PULL: begin
                        case (t)
                            3'd1: ;
                            3'd2: s <= s + 8'd1;
                            default: begin
                                if (op == OP_PLA) begin
                                    a      <= data_in;
                                    flag_n <= data_in[7];
                                    flag_z <= (data_in == 8'd0);
                                end else begin
                                    {flag_n, flag_v} <= data_in[7:6];
                                    {flag_d, flag_i, flag_z, flag_c} <= data_in[3:0];
                                end
                                t <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    M_BRK: begin
                        case (t)
                            3'd1: if (!is_int) pc <= pc + 16'd1;
                            3'd2, 3'd3: s <= s - 8'd1;
                            3'd4: begin
                                s      <= s - 8'd1;
                                flag_i <= 1'b1;
                                // Vector chosen late, so an NMI can hijack BRK/IRQ.
                                if (is_reset) begin
                                    vector <= 16'hfffc;
                                end else if (nmi_pending_next) begin
                                    vector      <= 16'hfffa;
                                    nmi_pending <= 1'b0;
                                end else begin
                                    vector <= 16'hfffe;
                                end
                            end
                            3'd5: tmp <= data_in;
                            default: begin
                                pc       <= {data_in, tmp};
                                is_reset <= 1'b0;
                                t        <= 3'd0;
                                take_int <= int_poll;
                            end
                        endcase
                    end

                    default: begin
                        t <= 3'd0;
                        take_int <= int_poll;
                    end
                endcase
            end
        end
    end

endmodule
