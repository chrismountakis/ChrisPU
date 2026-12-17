#!/bin/bash
# Builds the firmware and the menu and collects everything the SD card needs in sdcard/out/, laid out as the card:
#   BOOT.BIN  system_wrapper.bit.bin  boot.cfg  menu/menu.bin  games/doom.bin  games/tetris.bin  tests/*.bin
# Needs: Docker with the chrispu-armgcc image and the running vivado_container (bootgen), riscv64-elf-gcc.
# The programs (doom, colorbars, diag_mem) are taken as they are in software/*/build; build them with their own scripts first.
# The bitstream is build/system.bit.bin (made by: firmware/make_boot.sh path/to/system_wrapper.bit). Optional: BIT=path/to/file.bit.bin to use another one; SKIP_FW=1 to reuse build/BOOT.BIN as it is (programs only).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$HERE/..
BIT=${BIT:-$TOP/build/system.bit.bin}

if [ -z "$SKIP_FW" ]; then
  ( cd "$HERE" && make )                                  # fw.elf
  "$HERE/make_boot.sh" > /dev/null                         # build/BOOT.BIN
fi
"$TOP/software/menu/build_menu.sh" > /dev/null
"$TOP/software/tetris/build_tetris.sh" > /dev/null
"$TOP/software/coremark/build_coremark.sh" > /dev/null

OUT=$TOP/sdcard/out
rm -rf "$OUT"; mkdir -p "$OUT/menu" "$OUT/games" "$OUT/tests"
cp "$TOP/build/BOOT.BIN"                  "$OUT/BOOT.BIN"
cp "$BIT"                                 "$OUT/system_wrapper.bit.bin"
cp "$TOP/sdcard/boot.cfg"                 "$OUT/boot.cfg"
cp "$TOP/software/menu/build/menu.bin"          "$OUT/menu/menu.bin"
cp "$TOP/software/doom/build/doom.bin"          "$OUT/games/doom.bin"
cp "$TOP/software/tetris/build/tetris.bin"      "$OUT/games/tetris.bin"
cp "$TOP/software/colorbars/build/colorbars.bin" "$OUT/tests/colorbars.bin"
cp "$TOP/software/diag/build/diag_mem.bin"      "$OUT/tests/diag_mem.bin"
cp "$TOP/software/coremark/build/coremark.bin"  "$OUT/tests/coremark.bin"
# optional programs kept out of the repository (e.g. software/pacman, git-ignored): built and copied when present
if [ -x "$TOP/software/pacman/build_pacman.sh" ]; then
  "$TOP/software/pacman/build_pacman.sh" > /dev/null
  cp "$TOP/software/pacman/build/pacman.bin"  "$OUT/games/pacman.bin"
fi
echo; ( cd "$OUT" && find . -type f | sort | while read f; do printf '%10d  %s\n' "$(wc -c < "$f")" "$f"; done )
echo; echo "SD card contents are in $OUT (see sdcard/README.txt for how to put them on the card)"
