# 6502 FPGA - build and simulation
#
#   make sim                 run all testbenches
#   make sim_<name>          run sim/tb_<name>.v
#   make bit                 synthesise, place and route TOP for BOARD
#   make prog                load the bitstream into SRAM
#   make flash               write the bitstream to SPI flash
#   make lint                verilator lint of TOP
#
# Tools: system packages, or the copies scripts/local_tools.sh unpacks
# into tools/ (used automatically when present).

BOARD ?= colorlight_i5
TOP   ?= bringup_top

BUILD := build

# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------
COMMON_SRCS := $(wildcard rtl/common/*.v) $(wildcard rtl/video/*.v) $(wildcard rtl/cpu/*.v)
BOARD_SRCS  := $(wildcard rtl/board/$(BOARD)/*.v)
SYNTH_SRCS  := $(COMMON_SRCS) $(BOARD_SRCS)
LPF         := constraints/$(BOARD).lpf

ifeq ($(BOARD),colorlight_i5)
    NEXTPNR_ARGS := --25k --package CABGA381 --speed 6
    LOADER_BOARD := colorlight-i5
endif

# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------
# Tools unpacked by scripts/local_tools.sh take precedence when present.
local_tool = $(if $(wildcard tools/$(1)),$(CURDIR)/tools/$(1),$(1))

VERILATOR  ?= $(call local_tool,verilator)
YOSYS      ?= yosys
NEXTPNR    ?= $(call local_tool,nextpnr-ecp5)
ECPPACK    ?= $(call local_tool,ecppack)
LOADER     ?= openFPGALoader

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

$(BUILD)/$(TOP).json: $(SYNTH_SRCS)
	@mkdir -p $(BUILD)
	$(YOSYS) -q -l $(BUILD)/$(TOP).yosys.log -p "synth_ecp5 -abc9 -top $(TOP) -json $@" $(SYNTH_SRCS)

$(BUILD)/$(TOP).config: $(BUILD)/$(TOP).json $(LPF)
	$(NEXTPNR) $(NEXTPNR_ARGS) --json $< --lpf $(LPF) --textcfg $@ --log $(BUILD)/$(TOP).pnr.log

$(BUILD)/$(TOP).bit: $(BUILD)/$(TOP).config
	$(ECPPACK) --compress $< $@

.PHONY: synth bit prog flash clean
synth: $(BUILD)/$(TOP).json
bit:   $(BUILD)/$(TOP).bit

prog: $(BUILD)/$(TOP).bit
	$(LOADER) -b $(LOADER_BOARD) $<

flash: $(BUILD)/$(TOP).bit
	$(LOADER) -b $(LOADER_BOARD) -f $<

clean:
	rm -rf $(BUILD)
