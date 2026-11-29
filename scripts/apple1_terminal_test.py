#!/usr/bin/env python3
"""Exercise the Apple-1 machine on a real board over its serial terminal:
monitor commands, a program using an undocumented opcode (LAX), and Integer
BASIC (if it is in the ROM). Prints the session transcript.

usage: apple1_terminal_test.py [port]     (default /dev/ttyACM0, needs pyserial)
"""
import sys
import time

import serial

port = serial.Serial(sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyACM0", 115200, timeout=0.05)
log = []


def read_until(token, timeout=3.0):
    buf = b""
    end = time.time() + timeout
    while time.time() < end:
        buf += port.read(256)
        if token.encode() in buf:
            break
    text = buf.decode(errors="replace")
    log.append(text)
    return text


def line(text, wait=">", timeout=3.0):
    port.write(text.encode() + b"\r")
    return read_until(wait, timeout)


port.reset_input_buffer()
port.write(b"\x12")                       # Ctrl-R: reset
read_until("\\")
line("300: A9 48 20 03 F8 A9 49 20 03 F8 60", "\\")
line("300.30A", "\\")
line("300R", "\\")
line("10: 42", "\\")
line("320: A7 10 20 09 F8 8A 20 09 F8 60", "\\")
line("320R", "\\")
line("E000R", ">")
for text in ["10 REM 6502-FPGA ON ICESUGAR", "20 FOR I=1 TO 10",
             "30 PRINT I*I;\" \";", "40 NEXT I", "50 PRINT", "60 PRINT 6502*2", "70 END"]:
    line(text)
line("LIST")
line("RUN", ">", 10)
line("PRINT PEEK(77)")

sys.stdout.write("".join(log).replace("\r", ""))
