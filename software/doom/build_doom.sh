#!/bin/bash
# usage: build_doom.sh [max_frames]   max_frames > 0 builds the timedemo used by the simulator, 0 (default) the playable game
# -> build/doom.elf and build/doom.bin (linked at CORE_BASE, WAD inside)
# needs, see software/doom/README.txt: doomgeneric and doom1.wad in $REF, newlib headers (NEWLIB_INC), riscv64-elf-gcc (rv32 multilib)
set -e
HERE=$(cd "$(dirname "$0")" && pwd); REF=${REF:?set REF to the folder with doomgeneric and doom1.wad}; DG=$REF/doomgeneric/doomgeneric
OUT=$HERE/build; CC=riscv64-elf-gcc
INC=${NEWLIB_INC:-$REF/xpack-riscv-none-elf-gcc-12.5.0-1/riscv-none-elf/include}   # newlib headers only, nothing from that toolchain is run
mkdir -p "$OUT"
SRC=$(cd $DG && ls *.c | grep -vE '^(doomgeneric_|i_allegro|i_sdl)' ; echo doomgeneric.c)
SRC=$(echo "$SRC" | sort -u | sed "s|^|$DG/|")
FRAMES=${1:-0}
EXTRA=""; [ "$FRAMES" != 0 ] && EXTRA="-DTIMEDEMO"
$CC -march=rv32im_zicsr -mabi=ilp32 -Os -ffunction-sections -fdata-sections -w -static -nostartfiles -nostdlib \
  -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200 -DCMAP256 -DMAX_FRAMES=$FRAMES $EXTRA -DNORMALUNIX $DOOM_EXTRA \
  -isystem "$HERE/inc" -isystem "$INC" -I"$DG" -DWAD_PATH=\"$REF/doom1.wad\" -T"$HERE/../common/link.ld" -Wl,--gc-sections \
  "$HERE/crt0.S" "$HERE/port.c" "$HERE/minlibc.c" $SRC -lgcc -o "$OUT/doom${SUFFIX}.elf"
riscv64-elf-objcopy -O binary "$OUT/doom${SUFFIX}.elf" "$OUT/doom${SUFFIX}.bin"
riscv64-elf-size "$OUT/doom${SUFFIX}.elf"
ls -l "$OUT/doom${SUFFIX}.bin"
