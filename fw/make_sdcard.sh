#!/bin/bash
# Builds the firmware and the menu and collects everything the SD card needs in sdcard/out/, laid out as the card:
#   BOOT.BIN  system_wrapper.bit.bin  boot.cfg  menu/menu.bin  games/doom.bin  games/tetris.bin  games/pacman.bin  tests/*.bin
# Needs: Docker with the chrispu-armgcc image and the running vivado_container (bootgen), riscv64-elf-gcc.
# The programs (doom, colorbars, diag_mem) are taken as they are in sw/*/build; build them with their own scripts first.
# The bitstream is build/system.bit.bin (made by: fw/make_boot.sh path/to/system_wrapper.bit). Optional: BIT=path/to/file.bit.bin to use another one; SKIP_FW=1 to reuse build/BOOT.BIN as it is (programs only).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$HERE/..
BIT=${BIT:-$TOP/build/system.bit.bin}

if [ -z "$SKIP_FW" ]; then
  ( cd "$HERE" && make )                                  # fw.elf
  "$HERE/make_boot.sh" > /dev/null                         # build/BOOT.BIN
fi
"$TOP/sw/menu/build_menu.sh" > /dev/null
"$TOP/sw/tetris/build_tetris.sh" > /dev/null
"$TOP/sw/pacman/build_pacman.sh" > /dev/null
"$TOP/sw/coremark/build_coremark.sh" > /dev/null

OUT=$TOP/sdcard/out
rm -rf "$OUT"; mkdir -p "$OUT/menu" "$OUT/games" "$OUT/tests"
cp "$TOP/build/BOOT.BIN"                  "$OUT/BOOT.BIN"
cp "$BIT"                                 "$OUT/system_wrapper.bit.bin"
cp "$TOP/sdcard/boot.cfg"                 "$OUT/boot.cfg"
cp "$TOP/sw/menu/build/menu.bin"          "$OUT/menu/menu.bin"
cp "$TOP/sw/doom/build/doom.bin"          "$OUT/games/doom.bin"
cp "$TOP/sw/tetris/build/tetris.bin"      "$OUT/games/tetris.bin"
cp "$TOP/sw/pacman/build/pacman.bin"      "$OUT/games/pacman.bin"
cp "$TOP/sw/colorbars/build/colorbars.bin" "$OUT/tests/colorbars.bin"
cp "$TOP/sw/diag/build/diag_mem.bin"      "$OUT/tests/diag_mem.bin"
cp "$TOP/sw/coremark/build/coremark.bin"  "$OUT/tests/coremark.bin"
echo; ( cd "$OUT" && find . -type f | sort | while read f; do printf '%10d  %s\n' "$(wc -c < "$f")" "$f"; done )
echo; echo "SD card contents are in $OUT (see sdcard/README.txt for how to put them on the card)"
