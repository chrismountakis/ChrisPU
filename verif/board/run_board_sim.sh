#!/bin/bash
# usage: run_board_sim.sh image.bin [max_cycles]     env: BOARD_SNAP=1,5 BOARD_BTN=.. BOARD_SW=.. BOARD_I_LAT BOARD_D_LAT BOARD_OUT
# Builds the board-like model (no RVFI, no assertions, -O3) once and runs the image on it.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$HERE/../..; OBJ=$HERE/build/obj
mkdir -p "$OBJ"
FILES=$(grep -v '^//' $ROOT/verif/rtl.f | sed "s|^|$ROOT/|")
if [ ! -x "$OBJ/VChrisPU" ] || [ -n "$(find $ROOT/rtl $HERE/tb_board.cpp -newer $OBJ/VChrisPU 2>/dev/null | head -1)" ]; then
  echo "verilator: building board model"
  verilator --cc --exe --build -j 8 --sv -Wno-fatal -Wno-lint -Wno-style --no-timing -O3 --x-assign fast --x-initial fast \
    -CFLAGS -O3 --top-module ChrisPU --Mdir "$OBJ" -o VChrisPU $FILES $HERE/tb_board.cpp > "$OBJ.log" 2>&1 \
    || { tail -30 "$OBJ.log"; exit 1; }
fi
"$OBJ/VChrisPU" "$@"
