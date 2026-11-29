; 6502-fpga monitor
; =================
;
; A small machine-code monitor for the Apple-1 style machine. It is an
; original program, but it accepts the same command syntax as the Apple-1
; Woz Monitor, so the usual instructions apply:
;
;   XXXX            examine the byte at XXXX
;   XXXX.YYYY       dump XXXX to YYYY
;   .YYYY           dump from the last examined address to YYYY
;   XXXX: AA BB     store bytes from XXXX (also ": AA BB" to continue)
;   XXXXR           run the program at XXXX (it may return with RTS)
;
; Several commands may share a line ("300: A9 41 300R"). Hex digits only,
; upper or lower case (the keyboard port converts to upper case).
; Escape cancels the line, backspace/delete (or '_') edits it.
;
; With Integer BASIC in the ROM: E000R starts it, E2B3R re-enters it
; without clearing the program.
;
; Entry points for programs (stable):
;   $F800  jmp reset
;   $F803  jmp put_char       print A (CR prints a new line)
;   $F806  jmp get_char       wait for a key, return it in A (7-bit ASCII)
;   $F809  jmp put_hex_byte   print A as two hex digits
;   $F80C  jmp put_string     print the zero-terminated string at (str_ptr)
;
; I/O: Apple-1 style 6821 PIA
;   $D010 KBD    key (bit 7 set)      $D011 KBDCR  bit 7 = key ready
;   $D012 DSP    write = display      $D013 DSPCR
;                read bit 7 = busy

KBD      = $D010
KBDCR    = $D011
DSP      = $D012
DSPCR    = $D013

; Zero page
examine  = $30          ; last examined address (2 bytes)
store    = $32          ; next store address (2 bytes)
value    = $34          ; parsed hex value (2 bytes)
mode     = $36          ; 0, '.' or ':'
digits   = $37          ; hex digits parsed
str_ptr  = $38          ; string pointer for put_string (2 bytes)
fresh    = $3A          ; non-zero when the cursor is at the start of a line

line_buf = $0200        ; input line (up to 127 characters + 0)
LINE_MAX = 127

CR       = $0D
ESC      = $1B
BS       = $08
DEL      = $7F
RUBOUT   = '_'          ; the keyboard port sends this for backspace/delete

.segment "CODE"

; ---- Entry points ---------------------------------------------------------
        jmp reset
        jmp put_char
        jmp get_char
        jmp put_hex_byte
        jmp put_string

; ---- Reset ----------------------------------------------------------------
reset:  cld
        sei
        ldx #$FF
        txs
        ; Initialise the PIA as the Apple-1 does: data direction, then control.
        ldy #$7F
        sty DSP                 ; DSPCR bit 2 = 0: this sets the DDR
        lda #$A7
        sta KBDCR
        sta DSPCR
        lda #<banner
        sta str_ptr
        lda #>banner
        sta str_ptr+1
        jsr put_string
        lda #0
        sta fresh

; ---- Command loop -----------------------------------------------------------
prompt: jsr new_line
        lda #'\'
        jsr put_char
        ldx #0

read_key:
        jsr get_char
        cmp #CR
        beq got_line
        cmp #ESC
        beq prompt
        cmp #BS
        beq rub_out
        cmp #DEL
        beq rub_out
        cmp #RUBOUT
        beq rub_out
        cmp #' '
        bcc read_key            ; ignore other control characters
        cpx #LINE_MAX
        bcs read_key            ; line full
        sta line_buf,x
        inx
        jsr put_char
        jmp read_key

rub_out:
        cpx #0
        beq read_key
        dex
        lda #BS
        jsr put_char
        lda #' '
        jsr put_char
        lda #BS
        jsr put_char
        jmp read_key

got_line:
        lda #0
        sta line_buf,x
        sta mode
        lda #CR
        jsr put_char
        lda #1
        sta fresh
        ldy #0

next_item:
        lda line_buf,y
        beq prompt
        cmp #'.'
        beq set_mode
        cmp #':'
        beq set_store
        cmp #'R'
        beq run
        jsr parse_hex
        bcc have_value
        iny                     ; not a command or hex digit: skip it
        jmp next_item

set_store:
        lda examine
        sta store
        lda examine+1
        sta store+1
        lda #':'
set_mode:
        sta mode
        iny
        jmp next_item

run:    iny
        tya
        pha                     ; keep the line position across the call
        jsr new_line
        jsr run_program
        lda #0                  ; the program may have printed anything
        sta fresh
        pla
        tay
        jmp prompt              ; a returning program ends the line

run_program:
        jmp (examine)

have_value:
        lda mode
        cmp #':'
        beq store_byte
        cmp #'.'
        beq dump_range
        ; Plain address: examine it (silently if a range follows).
        lda value
        sta examine
        lda value+1
        sta examine+1
        lda line_buf,y
        cmp #'.'
        beq :+
        jsr put_address
        ldx #0
        lda (examine,x)
        jsr put_hex_byte
:       jmp next_item

store_byte:
        lda value
        ldx #0
        sta (store,x)
        inc store
        bne :+
        inc store+1
:       jmp next_item

; Dump from examine to value, 8 bytes per line.
dump_range:
        lda #0
        sta mode
        ldx #1                  ; first line needs an address
dump_loop:
        lda value               ; stop when value < examine
        cmp examine
        lda value+1
        sbc examine+1
        bcc dump_done
        txa
        bne dump_address
        lda examine
        and #$07
        bne dump_byte
dump_address:
        jsr put_address
        ldx #0
dump_byte:
        lda #' '
        jsr put_char
        lda (examine,x)
        jsr put_hex_byte
        inc examine
        bne dump_loop
        inc examine+1
        bne dump_loop           ; wrapped past $FFFF: stop
dump_done:
        jmp next_item

; Parse hex digits at line_buf,y into value. Carry clear if any were found.
parse_hex:
        lda #0
        sta value
        sta value+1
        sta digits
hex_loop:
        lda line_buf,y
        jsr hex_digit
        bcs hex_end
        ldx #4
hex_shift:
        asl value
        rol value+1
        dex
        bne hex_shift
        ora value
        sta value
        inc digits
        iny
        bne hex_loop
hex_end:
        lda digits
        beq hex_none
        clc
        rts
hex_none:
        sec
        rts

; Convert the ASCII hex digit in A to 0-15. Carry set if not a hex digit.
hex_digit:
        cmp #'0'
        bcc not_hex
        cmp #'9'+1
        bcc is_decimal
        cmp #'A'
        bcc not_hex
        cmp #'F'+1
        bcs not_hex
        sbc #'A'-10-1           ; carry is clear here
        clc
        rts
is_decimal:
        sbc #'0'-1              ; carry is clear here
        clc
        rts
not_hex:
        sec
        rts

; Start a new line unless the cursor is already at the start of one.
new_line:
        lda fresh
        bne :+
        lda #CR
        jsr put_char
:       lda #0
        sta fresh
        rts

; Print "XXXX:" for the examine address, on a new line.
put_address:
        jsr new_line
        lda examine+1
        jsr put_hex_byte
        lda examine
        jsr put_hex_byte
        lda #':'
        jmp put_char

; ---- Character I/O ----------------------------------------------------------
put_hex_byte:
        pha
        lsr
        lsr
        lsr
        lsr
        jsr put_hex_digit
        pla
        and #$0F
put_hex_digit:
        ora #'0'
        cmp #'9'+1
        bcc put_char
        adc #6                  ; carry is set: +7 gives 'A'..'F'
put_char:
        bit DSP
        bmi put_char
        sta DSP
        rts

get_char:
        lda KBDCR
        bpl get_char
        lda KBD
        and #$7F
        rts

put_string:
        ldy #0
string_loop:
        lda (str_ptr),y
        beq string_done
        jsr put_char
        iny
        bne string_loop
string_done:
        rts

banner: .byte CR, "6502-FPGA MONITOR", 0

; ---- Interrupts ---------------------------------------------------------------
irq_handler:
        rti

.segment "VECTORS"
        .word irq_handler       ; NMI
        .word reset             ; RESET
        .word irq_handler       ; IRQ/BRK
