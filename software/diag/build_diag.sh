#!/bin/bash
# -> build/diag_mbox.bin, diag_mem.bin, diag_load.bin and diag_ord.bin (linked at CORE_BASE like the other programs)
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
for v in mbox mem load ord; do
  D=$(echo $v | tr a-z A-Z)
  riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
    -DDIAG_$D -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/diag.c" -lgcc -o "$HERE/build/diag_$v.elf"
  riscv64-elf-objcopy -O binary "$HERE/build/diag_$v.elf" "$HERE/build/diag_$v.bin"
  riscv64-elf-size "$HERE/build/diag_$v.elf" | tail -1
done
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 -Os -ffreestanding -nostdlib -nostartfiles -static -Wall \
  -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/rdcycle_order.c" -lgcc -o "$HERE/build/rdcycle_order.elf"
riscv64-elf-objcopy -O binary "$HERE/build/rdcycle_order.elf" "$HERE/build/rdcycle_order.bin"
