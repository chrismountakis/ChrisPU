#!/bin/bash
# -> build/tetris.bin, linked at CORE_BASE like the other core programs (goes on the card as games/tetris.bin)
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
  -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/tetris.c" -lgcc -o "$HERE/build/tetris.elf"
riscv64-elf-objcopy -O binary "$HERE/build/tetris.elf" "$HERE/build/tetris.bin"
riscv64-elf-size "$HERE/build/tetris.elf"
