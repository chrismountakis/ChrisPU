# ChrisPU

A 2-wide out-of-order RV32IM core with a small SoC, for the ZedBoard (Zynq-7020, 100 MHz). It boots from an SD card and shows a menu on HDMI.

## Folders

| Folder | Contents |
|---|---|
| `rtl/` | the core, caches, BTBs, LSU, video scaler |
| `bd/`, `xdc/` | Vivado block design and ZedBoard pin constraints |
| `create_project.tcl` | creates the Vivado project (Vivado 2021.1) |
| `fw/` | ARM boot firmware (reads the SD card, programs the FPGA, starts the core) |
| `sw/` | programs for the core: menu, Doom, Pac-Man, Tetris, CoreMark, tests |
| `sdcard/` | SD card layout (`boot.cfg`) and how to play |
| `verif/` | verification against Spike |

## Build

1. `vivado -mode batch -source create_project.tcl`, then run synthesis and implementation.
2. `cd fw && make image && make`, then `fw/make_boot.sh path/to/system_wrapper.bit` (writes `build/BOOT.BIN` and `build/system.bit.bin`).
3. Build the programs with `sw/*/build_*.sh`. 
   - CoreMark: `COREMARK_SRC=<EEMBC coremark source folder> sw/coremark/build_coremark.sh`
   - Doom: `REF=<folder> sw/doom/build_doom.sh`, where `REF` holds `doomgeneric` (github.com/ozkl/doomgeneric), `doom1.wad` and the newlib headers of a RISC-V toolchain (details in `sw/doom/README.txt`)
4. `fw/make_sdcard.sh` collects the card contents in `sdcard/out/`. Copy them to a FAT32 card (`sdcard/README.txt`), set the boot jumpers to SD and power the board.

## Verification

`make -C verif all-checks` (needs Verilator, Spike and a RISC-V GCC, see `verif/README.md`).
