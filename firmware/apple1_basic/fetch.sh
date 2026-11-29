#!/bin/sh
# Download Apple-1 Integer BASIC (Steve Wozniak, 1976) as ca65 source:
# Eric Smith's disassembly, adapted to ca65 by Jeff Tranter.
# Apple's code is not stored in this repository; it is fetched for your own
# use and assembled into the ROM when present.
set -e
cd "$(dirname "$0")"
mkdir -p vendor
[ -s vendor/a1basic.s ] || curl -sfL -o vendor/a1basic.s \
    https://raw.githubusercontent.com/jefftranter/6502/master/asm/a1basic/a1basic.s
echo "vendor/a1basic.s: $(wc -l < vendor/a1basic.s) lines"
