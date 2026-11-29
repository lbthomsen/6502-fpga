#!/usr/bin/env python3
"""Convert Tom Harte's 6502 single-step tests (JSON) into a word stream for
tb_cpu_harte.v ($readmemh, 32-bit words).

Per test:
    {opcode, n_init_ram, n_cycles, n_final_ram}         one word, 8 bits each
    {pc, a, x}  {y, s, p, 0}                            initial registers
    {addr, data, 0} * n_init_ram                         initial memory
    {addr, data, rw} * n_cycles                          bus cycles (rw: 1 = read)
    {pc, a, x}  {y, s, p, 0}                            final registers
    {addr, data, 0} * n_final_ram                        final memory
The stream ends with a zero word.

usage: harte_to_hex.py <json dir> <tests per opcode> <out.hex>
"""
import json
import os
import sys


def regs(state):
    return [
        (state["pc"] << 16) | (state["a"] << 8) | state["x"],
        (state["y"] << 24) | (state["s"] << 16) | (state["p"] << 8),
    ]


def main():
    src, per_op, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    words = []
    tests = 0
    for name in sorted(os.listdir(src)):
        if not name.endswith(".json"):
            continue
        opcode = int(name[:2], 16)
        with open(os.path.join(src, name)) as f:
            cases = json.load(f)
        step = max(1, len(cases) // per_op)
        for case in cases[::step][:per_op]:
            ini, fin, cyc = case["initial"], case["final"], case["cycles"]
            words.append((opcode << 24) | (len(ini["ram"]) << 16) | (len(cyc) << 8) | len(fin["ram"]))
            words += regs(ini)
            words += [(a << 16) | (d << 8) for a, d in ini["ram"]]
            words += [(a << 16) | (d << 8) | (1 if rw == "read" else 0) for a, d, rw in cyc]
            words += regs(fin)
            words += [(a << 16) | (d << 8) for a, d in fin["ram"]]
            tests += 1
    words.append(0)
    with open(out, "w") as f:
        f.write("\n".join("%08x" % w for w in words) + "\n")
    print("%d tests, %d words" % (tests, len(words)))


if __name__ == "__main__":
    main()
