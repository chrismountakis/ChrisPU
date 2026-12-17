#!/bin/bash
# -> build/hello${SUFFIX}.bin, linked at CORE_BASE like the Doom image.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
  $EXTRA -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/hello.c" -lgcc -o "$HERE/build/hello${SUFFIX}.elf"
riscv64-elf-objcopy -O binary "$HERE/build/hello${SUFFIX}.elf" "$HERE/build/hello${SUFFIX}.bin"
riscv64-elf-size "$HERE/build/hello${SUFFIX}.elf"
