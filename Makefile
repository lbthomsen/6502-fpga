# 6502 FPGA - build and simulation
#
#   make sim                 run all testbenches
#   make sim_<name>          run sim/tb_<name>.v
#   make bit                 synthesise, place and route TOP for BOARD
#   make prog                load the bitstream (SRAM on ECP5, flash on iCESugar)
#   make flash               write the bitstream to SPI flash
#   make lint                verilator lint of TOP
#
# Boards: BOARD=colorlight_i5 (default, ECP5) or BOARD=icesugar (iCE40UP5K).
#
# Tools: system packages, or the copies scripts/local_tools.sh unpacks
# into tools/ (used automatically when present).

BOARD ?= colorlight_i5

ifeq ($(BOARD),colorlight_i5)
    ARCH         := ecp5
    TOP          ?= bringup_top
    NEXTPNR_ARGS := --25k --package CABGA381 --speed 6
    LOADER_BOARD := colorlight-i5
else ifeq ($(BOARD),icesugar)
    ARCH         := ice40
    TOP          ?= icesugar_bringup_top
    NEXTPNR_ARGS := --up5k --package sg48
else
    $(error unknown BOARD $(BOARD))
endif

BUILD := build
FPGA_BUILD := $(BUILD)/$(BOARD)

# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------
COMMON_SRCS := $(wildcard rtl/common/*.v) $(wildcard rtl/video/*.v) $(wildcard rtl/cpu/*.v) \
               $(wildcard rtl/machines/*/*.v)
BOARD_SRCS  := $(wildcard rtl/board/$(BOARD)/*.v)
SYNTH_SRCS  := $(COMMON_SRCS) $(BOARD_SRCS)
CONSTRAINTS := $(wildcard constraints/$(BOARD).lpf constraints/$(BOARD).pcf)

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------
# Tools unpacked by scripts/local_tools.sh take precedence when present.
local_tool = $(if $(wildcard tools/$(1)),$(CURDIR)/tools/$(1),$(1))

VERILATOR  ?= $(call local_tool,verilator)
YOSYS      ?= yosys
NEXTPNR    ?= $(call local_tool,nextpnr-$(ARCH))
ECPPACK    ?= $(call local_tool,ecppack)
ICEPACK    ?= $(call local_tool,icepack)
LOADER     ?= openFPGALoader
ICESPROG   ?= icesprog
CA65       ?= $(call local_tool,ca65)
LD65       ?= $(call local_tool,ld65)

# ---------------------------------------------------------------------------
# Firmware
# ---------------------------------------------------------------------------
FW := $(BUILD)/firmware

$(FW)/monitor.bin: firmware/monitor/monitor.s firmware/monitor/monitor.cfg
	@mkdir -p $(FW)
	$(CA65) -o $(FW)/monitor.o -l $(FW)/monitor.lst $<
	$(LD65) -C firmware/monitor/monitor.cfg -m $(FW)/monitor.map -o $@ $(FW)/monitor.o

# Apple-1 Integer BASIC: only if fetched (firmware/apple1_basic/fetch.sh).
# HIMEM defaults to $D000 instead of $1000 (all RAM below the I/O area).
BASIC_SRC := $(wildcard firmware/apple1_basic/vendor/a1basic.s)
BASIC_BIN := $(if $(BASIC_SRC),$(FW)/a1basic.bin)

$(FW)/a1basic.bin: $(BASIC_SRC) firmware/apple1_basic/a1basic.cfg
	@mkdir -p $(FW)
	sed '/LDA     #\$$10/{N;s/LDA     #\$$10\(\n *STA     himem+1\)/LDA     #$$D0\1/}' $< > $(FW)/a1basic.s
	@grep -q 'LDA     #\$$D0' $(FW)/a1basic.s || (echo "HIMEM patch failed"; false)
	$(CA65) -o $(FW)/a1basic.o -l $(FW)/a1basic.lst $(FW)/a1basic.s
	$(LD65) -C firmware/apple1_basic/a1basic.cfg -o $@ $(FW)/a1basic.o

$(FW)/apple1_rom.hex: firmware/make_rom.py $(FW)/monitor.bin $(BASIC_BIN)
	python3 -I firmware/make_rom.py 0xe000 0x2000 $@ 0xe000 $(FW)/a1basic.bin 0xf800 $(FW)/monitor.bin

.PHONY: firmware
firmware: $(FW)/apple1_rom.hex

# ---------------------------------------------------------------------------
# Simulation
# ---------------------------------------------------------------------------
SIM_TBS   := $(patsubst sim/tb_%.v,%,$(wildcard sim/tb_*.v))
SIM_FLAGS := --binary --timing -j 0 -Wall -Wno-fatal -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL \
             -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
             -Wno-INITIALDLY -Wno-BLKSEQ -Isim -Irtl/sim_models

.PHONY: sim
sim: $(addprefix sim_,$(SIM_TBS))

sim_%: sim/tb_%.v $(COMMON_SRCS)
	@mkdir -p $(BUILD)/sim
	@$(VERILATOR) $(SIM_FLAGS) --top-module tb_$* -Mdir $(BUILD)/sim/obj_$* \
		$< $(COMMON_SRCS) $(wildcard rtl/sim_models/*.v) $(SIM_EXTRA_$*) > $(BUILD)/sim/$*.build.log 2>&1 \
		|| (cat $(BUILD)/sim/$*.build.log; false)
	@cd $(BUILD)/sim && ./obj_$*/Vtb_$* | tee $*.log
	@! grep -q FAIL $(BUILD)/sim/$*.log

# CPU test vectors (downloaded by sim/vectors/fetch.sh, converted to hex).
$(BUILD)/sim/klaus.hex: sim/vectors/klaus/6502_functional_test.bin
	@mkdir -p $(BUILD)/sim
	python3 -I -c "import sys; d=open(sys.argv[1],'rb').read(); open(sys.argv[2],'w').write('\\n'.join('%02x' % b for b in d) + '\\n')" $< $@

sim/vectors/klaus/6502_functional_test.bin:
	sim/vectors/fetch.sh

sim_cpu_klaus: $(BUILD)/sim/klaus.hex

# Tom Harte single-step tests: HARTE_TESTS per opcode (of 10000).
HARTE_TESTS ?= 1000
$(BUILD)/sim/harte.hex: sim/vectors/harte_to_hex.py $(wildcard sim/vectors/harte/*.json)
	@mkdir -p $(BUILD)/sim
	@test -d sim/vectors/harte || (echo "run: sim/vectors/fetch.sh harte"; false)
	python3 -I sim/vectors/harte_to_hex.py sim/vectors/harte $(HARTE_TESTS) $@

sim_cpu_harte: $(BUILD)/sim/harte.hex

sim_apple1: $(FW)/apple1_rom.hex
sim_apple1_hdmi: $(FW)/apple1_rom.hex
SIM_EXTRA_apple1_hdmi := $(BOARD_SRCS)

# The bring-up top needs board sources (with simulation models of ECP5 cells).
SIM_EXTRA_bringup_top := $(BOARD_SRCS)

# ---------------------------------------------------------------------------
# Lint and FPGA build
# ---------------------------------------------------------------------------
.PHONY: lint
lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
		-Wno-TIMESCALEMOD -Wno-PINMISSING -Wno-PINCONNECTEMPTY -Wno-PROCASSINIT -Wno-fatal \
		-Irtl/sim_models --top-module $(TOP) \
		$(SYNTH_SRCS) $(wildcard rtl/sim_models/*.v)

# Only the modules TOP uses are synthesised; files for the other
# architecture's primitives are left out.
ifeq ($(ARCH),ecp5)
    ARCH_SRCS := $(SYNTH_SRCS)
    BITFILE   := $(FPGA_BUILD)/$(TOP).bit
else
    ARCH_SRCS := $(filter-out rtl/video/dvi_out.v,$(SYNTH_SRCS))
    BITFILE   := $(FPGA_BUILD)/$(TOP).bin
endif

$(FPGA_BUILD)/$(TOP).json: $(ARCH_SRCS) $(FW)/apple1_rom.hex
	@mkdir -p $(FPGA_BUILD)
	$(YOSYS) -q -l $(FPGA_BUILD)/$(TOP).yosys.log -p "synth_$(ARCH) -abc9 -top $(TOP) -json $@" $(ARCH_SRCS)

# ECP5: nextpnr -> ecppack
$(FPGA_BUILD)/$(TOP).config: $(FPGA_BUILD)/$(TOP).json $(CONSTRAINTS)
	$(NEXTPNR) $(NEXTPNR_ARGS) --json $< --lpf $(CONSTRAINTS) --textcfg $@ --log $(FPGA_BUILD)/$(TOP).pnr.log

$(FPGA_BUILD)/$(TOP).bit: $(FPGA_BUILD)/$(TOP).config
	$(ECPPACK) --compress $< $@

# iCE40: nextpnr -> icepack
$(FPGA_BUILD)/$(TOP).asc: $(FPGA_BUILD)/$(TOP).json $(CONSTRAINTS)
	$(NEXTPNR) $(NEXTPNR_ARGS) --json $< --pcf $(CONSTRAINTS) --asc $@ --log $(FPGA_BUILD)/$(TOP).pnr.log

$(FPGA_BUILD)/$(TOP).bin: $(FPGA_BUILD)/$(TOP).asc
	$(ICEPACK) $< $@

.PHONY: synth bit prog flash clean
synth: $(FPGA_BUILD)/$(TOP).json
bit:   $(BITFILE)

ifeq ($(ARCH),ecp5)
prog: $(BITFILE)
	$(LOADER) -b $(LOADER_BOARD) $<

flash: $(BITFILE)
	$(LOADER) -b $(LOADER_BOARD) -f $<
else
# The iCESugar boots from SPI flash (J3 jumpers on "Prog flash").
prog flash: $(BITFILE)
	$(ICESPROG) -w $<
endif

clean:
	rm -rf $(BUILD)
