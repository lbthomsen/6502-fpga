#!/usr/bin/env python3
"""Combine binaries into a ROM image and write it as $readmemh hex.

usage: make_rom.py <rom base> <rom size> <out.hex> [<load address> <file.bin>]...
Missing input files are skipped (their area stays $FF).
"""
import os
import sys


def main():
    base, size, out = int(sys.argv[1], 0), int(sys.argv[2], 0), sys.argv[3]
    rom = bytearray([0xFF] * size)
    args = sys.argv[4:]
    for load, path in zip(args[0::2], args[1::2]):
        load = int(load, 0)
        if not os.path.exists(path):
            print("make_rom: %s not found, leaving $%04X empty" % (path, load))
            continue
        data = open(path, "rb").read()
        offset = load - base
        if offset < 0 or offset + len(data) > size:
            sys.exit("make_rom: %s ($%04X, %d bytes) does not fit" % (path, load, len(data)))
        rom[offset:offset + len(data)] = data
        print("make_rom: $%04X-$%04X %s" % (load, load + len(data) - 1, path))
    with open(out, "w") as f:
        f.write("\n".join("%02x" % b for b in rom) + "\n")


if __name__ == "__main__":
    main()
