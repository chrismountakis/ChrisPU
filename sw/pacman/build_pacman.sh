#!/bin/bash
# -> build/pacman.bin, linked at CORE_BASE like the other core programs (goes on the card as games/pacman.bin, with video = 224x288)
# make_port.py makes pacman_board.c from the unmodified original in core/ first.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
python3 "$HERE/make_port.py" > /dev/null
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -fno-builtin -nostdlib -nostartfiles -static -Wall -Wno-unused-function \
  -fno-tree-loop-distribute-patterns -T"$HERE/link.ld" -Wl,--gc-sections \
  "$HERE/crt0.S" "$HERE/pacman_board.c" -lgcc -o "$HERE/build/pacman.elf"
riscv64-elf-objcopy -O binary "$HERE/build/pacman.elf" "$HERE/build/pacman.bin"
riscv64-elf-size "$HERE/build/pacman.elf"
