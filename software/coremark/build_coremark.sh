#!/bin/bash
# -> build/coremark${SUFFIX}.bin, linked at CORE_BASE like the other programs. Prints the result on the console when it ends.
# ITERATIONS is fixed so that the run lasts at least 10 s (CoreMark rule): about 130 iterations/s uncached at 100 MHz, 1500 = about 11 s.
# OPT="-O3 -finline-limit=200 -funroll-loops" for the tuned build. The flags are printed in the result.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); mkdir -p "$HERE/build"
CM=${COREMARK_SRC:?set COREMARK_SRC to the CoreMark source folder (the one with core_main.c)}
OPT=${OPT:--O2}; ITER=${ITERATIONS:-1500}
riscv64-elf-gcc -march=rv32im_zicsr -mabi=ilp32 $OPT -ffreestanding -nostdlib -nostartfiles -static -fno-tree-loop-distribute-patterns \
  -DITERATIONS=$ITER -DPERFORMANCE_RUN=1 -DTOTAL_DATA_SIZE=2000 -DFLAGS_STR="\"$OPT\"" -I"$HERE" -I"$CM" \
  -T"$HERE/../common/link.ld" -Wl,--gc-sections "$HERE/../common/crt0.S" "$HERE/core_portme.c" \
  "$CM/core_main.c" "$CM/core_list_join.c" "$CM/core_matrix.c" "$CM/core_state.c" "$CM/core_util.c" \
  -lgcc -o "$HERE/build/coremark${SUFFIX}.elf"
riscv64-elf-objcopy -O binary "$HERE/build/coremark${SUFFIX}.elf" "$HERE/build/coremark${SUFFIX}.bin"
riscv64-elf-size "$HERE/build/coremark${SUFFIX}.elf"
