#!/bin/bash
# -> build/colorbars.bin, linked at CORE_BASE.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
  -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/colorbars.c" -lgcc -o "$HERE/build/colorbars.elf"
riscv64-elf-objcopy -O binary "$HERE/build/colorbars.elf" "$HERE/build/colorbars.bin"
riscv64-elf-size "$HERE/build/colorbars.elf"
