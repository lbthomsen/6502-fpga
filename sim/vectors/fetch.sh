#!/bin/sh
# Download third-party CPU test vectors (not stored in this repository).
#   klaus/      Klaus Dormann's 6502 functional test (GPL-3.0)
#               https://github.com/Klaus2m5/6502_65C02_functional_tests
#   harte/      Tom Harte's single-step tests, NMOS 6502, all 256 opcodes (MIT)
#               https://github.com/SingleStepTests/65x02
set -e
cd "$(dirname "$0")"

klaus=https://raw.githubusercontent.com/Klaus2m5/6502_65C02_functional_tests/master/bin_files
mkdir -p klaus
for f in 6502_functional_test.bin 6502_functional_test.lst; do
    [ -f "klaus/$f" ] || curl -sfL -o "klaus/$f" "$klaus/$f"
done

if [ "$1" = "harte" ]; then
    harte=https://raw.githubusercontent.com/SingleStepTests/65x02/main/6502/v1
    mkdir -p harte
    # All 256 opcodes (documented and undocumented).
    ops=$(python3 -I -c "print(' '.join('%02x' % i for i in range(256)))")
    for op in $ops; do
        [ -s "harte/$op.json" ] || echo "$op"
    done | xargs -P 8 -I OP curl -sfL --remove-on-error -o harte/OP.json "$harte/OP.json"
    echo "$(ls harte | wc -l) opcode files"
fi
