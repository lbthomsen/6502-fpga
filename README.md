# 6502-fpga

An Apple IIe and a Commodore 64 on one FPGA. They share a 6502 core, an HDMI
video path, and a run-time configurable CPU clock, so you can single-step the
machine and watch its buses on LED boards.

Detailed documentation: <https://stm32world.com/wiki/FPGA_6502_(Apple_IIe_and_C64)>

## Hardware

- **Colorlight i5** (Lattice ECP5 LFE5U-25F-6BG381C) on the Colorlight
  extension board. HDMI out, 8 MB SDRAM, 25 MHz oscillator.
- **LED/button I/O boards** (8 channels each). Each channel is one FPGA pin:
  drive it high to light the LED, or read it as an input, where the button
  pulls it high (the board has a 10k pull-down and RC filtering). See
  <https://stm32world.com/wiki/ColorLight_I5>.

| Group  | Use                     |
|--------|-------------------------|
| pmodd  | LEDs: address bus 15..8 |
| pmode  | LEDs: address bus 7..0  |
| pmodf  | LEDs: data bus 7..0     |
| pmodg  | LEDs: status            |
| pmodi  | Buttons: clock control  |
| pmodk/l| Reserved: SD card, keyboard |

Status LEDs: 0 sync, 1 rw, 2 cpu_ce, 3 running, 4..6 speed, 7 heartbeat.

Buttons: 0 run/stop, 1 step cycle, 2 step instruction, 3 slower, 4 faster,
5 reset, 6 next video pattern.

Speeds: 1 Hz, 2 Hz, 5 Hz, 10 Hz, 100 Hz, 1 kHz, 10 kHz, full machine speed.

## Layout

```
constraints/          LPF pin constraints per board
rtl/common/           clock_control, debounce
rtl/video/            video_timing, tmds_encoder, dvi_out, test_pattern
rtl/cpu/              6502 core (in progress)
rtl/board/<board>/    PLL and top levels for a board
rtl/sim_models/       ECP5 primitive models and an HDMI capture model (simulation only)
sim/                  testbenches (tb_<name>.v -> make sim_<name>)
doc/datasheets/       W65C02S, ECP5 family and sysIO datasheets
doc/wiki/             source of the wiki page
```

## Tools

Install these on Debian/Ubuntu:

```
sudo apt install yosys nextpnr-ecp5 fpga-trellis verilator iverilog gtkwave openfpgaloader
```

If the system has no verilator, the Makefile uses a copy unpacked into
`tools/root` (`apt-get download verilator && dpkg -x verilator_*.deb tools/root`).

## Building

```
make sim                 # all testbenches
make sim_bringup_top     # full design incl. HDMI decode -> build/sim/bringup_*.ppm
make lint
make bit                 # TOP=bringup_top BOARD=colorlight_i5 by default
make prog                # load into SRAM with openFPGALoader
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

1. Board bring-up: clock control, LED/button boards, HDMI test pattern. Done
   in simulation; not yet tested on hardware.
2. Cycle-accurate 6502 core, verified with Klaus Dormann's functional test.
3. Apple IIe: memory map, soft switches, text/lores/hires video, keyboard.
4. C64: PLA banking, VIC-II, CIA, SID.
5. SD card (SPI) with floppy images: Disk II for the IIe, 1541 for the C64.
6. Aux memory and disk image buffers in SDRAM.
