#!/bin/bash
# -> build/menu.bin, linked at CORE_BASE like the other core programs. It goes on the SD card as menu/menu.bin (see boot.cfg)
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
  -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/menu.c" -lgcc -o "$HERE/build/menu.elf"
riscv64-elf-objcopy -O binary "$HERE/build/menu.elf" "$HERE/build/menu.bin"
riscv64-elf-size "$HERE/build/menu.elf"
