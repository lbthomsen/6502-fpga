# 6502-fpga

An Apple IIe and a Commodore 64 on an FPGA. They share a cycle-accurate 6502
core, an HDMI video path, and a run-time configurable CPU clock, so you can
single-step the machine and watch its buses on LED boards. Along the way there
is an Apple-1 style machine with Integer BASIC that runs on both supported
boards.

Detailed documentation: <https://stm32world.com/wiki/FPGA_6502_(Apple_IIe_and_C64)>

## Status

- **6502 core**: all 256 NMOS opcodes, documented and undocumented. Passes
  Klaus Dormann's functional test, and all 2,560,000 of Tom Harte's
  single-step tests, matching a real chip cycle by cycle.
- **Apple-1 style machine**: running on a real iCESugar v1.5 and a real
  Colorlight i5, with the monitor and Integer BASIC on a serial terminal. On
  the Colorlight its 40x24 screen is also shown on HDMI.
- **Colorlight bring-up** (HDMI test pattern, LED/button boards, clock
  control): verified in simulation, bitstream builds.

## Hardware

### Colorlight i5 (`BOARD=colorlight_i5`, default)

Lattice ECP5 LFE5U-25F-6BG381C on the Colorlight extension board: HDMI out,
8 MB SDRAM, 25 MHz oscillator. LED/button I/O boards (8 channels each; each
channel is one FPGA pin, driven high to light the LED, or read as an input
that the button pulls high; the board has a 10k pull-down and RC filtering),
see <https://stm32world.com/wiki/ColorLight_I5>.

The extension board headers P2..P6 each carry two 8-pin groups, A (upper)
and B (lower), each with its own 3V3 and GND; one I/O board per group.
Channel n of a board is IOn+1 of its group (standard PMOD order).

| Header group | litex name | Use                     |
|--------------|------------|-------------------------|
| P2B          | pmodd      | LEDs: address bus 15..8 |
| P3A          | pmode      | LEDs: address bus 7..0  |
| P3B          | pmodf      | LEDs: data bus 7..0     |
| P4A          | pmodg      | LEDs: status            |
| P5A          | pmodi      | Buttons: clock control  |
| P6A/P6B      | pmodk/l    | Reserved: SD card, keyboard |

Avoid P2A (shares the on-module LED and reset), P4B (only 6 pins) and P5B
(shares the serial port). The button inputs have internal pull-downs, so the
machines run normally without a button board.

### iCESugar v1.5 (`BOARD=icesugar`)

Lattice iCE40UP5K: 5280 LUTs, 128 KB SPRAM, 12 MHz oscillator, iCELink USB
(drag-and-drop/`icesprog` programming plus a serial port). With the J5 jumpers
fitted the serial port uses pins 4/6, so PMOD1 is not available. PMOD2 takes
an LED board (DIP switches 1-2 select address high/low, data or status), and
PMOD3 takes the button board. Without a button board the pins read high
through pull-ups and are ignored. The RGB LED is green while running and red
while stopped.

### LED and button functions (both boards)

Status LEDs: 0 sync, 1 rw, 2 cpu_ce, 3 running, 4..6 speed, 7 heartbeat.

Buttons: 0 run/stop, 1 step cycle, 2 step instruction, 3 slower, 4 faster,
5 reset (6 = next video pattern in the Colorlight bring-up).

Speeds: 1 Hz, 2 Hz, 5 Hz, 10 Hz, 100 Hz, 1 kHz, 10 kHz, full machine speed.

## Apple-1 style machine

```
$0000-$CFFF  RAM (52 KB)
$D010-$D013  PIA: keyboard and display on the serial terminal (115200 8N1)
$E000-$EFFF  Apple-1 Integer BASIC (if fetched, see below)
$F800-$FFFF  monitor
```

On the Colorlight the screen also appears on HDMI (640x480, 40x24
characters, blinking `@` cursor, scrolling). Ctrl-L clears it, like the
Apple-1's CLEAR SCREEN key.

The monitor (`firmware/monitor/monitor.s`) is an original program that uses
the Woz Monitor's command syntax: `XXXX`, `XXXX.YYYY`, `XXXX: AA BB`,
`XXXXR`. `E000R` starts BASIC; `E2B3R` re-enters it without losing the
program. Ctrl-R resets the CPU. Programs can call `$F803` put_char,
`$F806` get_char, `$F809` put_hex_byte and `$F80C` put_string.

Apple's BASIC is not stored here. `firmware/apple1_basic/fetch.sh` downloads
it as source (Eric Smith's disassembly, adapted to ca65 by Jeff Tranter), and
the build assembles it with HIMEM set to $D000. BASIC treats a key typed while
it is busy as "break", so wait for the `>` prompt before typing the next line
(or paste with a per-line delay).

```
firmware/apple1_basic/fetch.sh
make bit BOARD=icesugar TOP=icesugar_apple1_top
make prog BOARD=icesugar TOP=icesugar_apple1_top
scripts/apple1_terminal_test.py /dev/ttyACM0       # needs pyserial

make prog TOP=apple1_top                           # Colorlight (with HDMI)
microcom -p /dev/ttyACM0 -s 115200
```

## Layout

```
constraints/          pin constraints per board (.lpf ECP5, .pcf iCE40)
rtl/common/           clock_control, debounce, uart_rx, uart_tx
rtl/video/            video_timing, tmds_encoder, dvi_out, test_pattern,
                      text_screen (+ make_font.py, text_font.hex)
rtl/cpu/              cpu_6502: cycle-accurate NMOS 6502
rtl/machines/         machines (apple1)
rtl/board/<board>/    PLL and top levels for a board
rtl/sim_models/       ECP5 primitive models and an HDMI capture model (simulation only)
firmware/             monitor, Apple-1 BASIC fetch/build, ROM image tool
sim/                  testbenches (tb_<name>.v -> make sim_<name>)
sim/vectors/          fetch.sh + converters for third-party CPU test vectors
scripts/              local_tools.sh (toolchain without root), hardware tests
doc/datasheets/       W65C02S, ECP5 family and sysIO datasheets
doc/wiki/             source of the wiki page
```

## Tools

Install these on Debian/Ubuntu:

```
sudo apt install yosys nextpnr-ecp5 nextpnr-ice40 fpga-trellis fpga-icestorm \
                 verilator cc65 gtkwave openfpgaloader
```

Without root, `scripts/local_tools.sh` unpacks verilator, nextpnr (ecp5 and
ice40), trellis, icestorm and cc65 into `tools/`; the Makefile then uses them
automatically. `icesprog` (from the iCESugar repository) programs the iCESugar.

## Building

```
sim/vectors/fetch.sh     # Klaus Dormann's test (add 'harte' for Tom Harte's)
make sim                 # all testbenches
make sim_cpu_harte HARTE_TESTS=10000   # the full 2.56M Harte tests
make bit                 # TOP and BOARD select the design
make prog                # ECP5: load into SRAM; iCESugar: write flash
make flash               # write to SPI flash
```

## Design notes

- Everything runs on one system clock. The CPU and its bus peripherals
  advance only on `cpu_ce`, which `clock_control` produces. Video keeps
  running while the CPU is stopped or single-stepped.
- At full speed `cpu_ce` follows the machine's own `machine_ce`, so CPU and
  video timing stay cycle-exact.
- The HDMI output is DVI: 640x480 at 60 Hz, with a 25 MHz pixel clock and a
  125 MHz DDR bit clock.

## Roadmap

1. 65C02 option for the enhanced Apple IIe.
2. Apple IIe: memory map, soft switches, text/lores/hires video, keyboard.
3. C64: PLA banking, VIC-II, CIA, SID.
4. SD card (SPI) with floppy images: Disk II for the IIe, 1541 for the C64.
5. Aux memory and disk image buffers in SDRAM.
