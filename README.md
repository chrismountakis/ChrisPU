# ChrisPU

A superscalar out-of-order RISC-V core, written in SystemVerilog. ChrisPU is a 2-wide RV32IM core with register
renaming, speculative execution and a two-level branch predictor. It runs on a ZedBoard (Zynq-7020) at 100 MHz,
boots from an SD card into a menu on HDMI, and plays Doom at about 30 frames per second.

<p align="center"><img src="docs/images/doom_board.jpg" alt="Doom on a monitor, rendered by ChrisPU on the ZedBoard in front of it" width="70%"></p>

*Doom running on ChrisPU. Every frame is drawn by the core in software. The FPGA board is the ZedBoard in front of
the monitor.*

**[Report (PDF)](docs/ChrisPU_report.pdf)** ·
**[Talk slides (PDF)](docs/talks/ChrisPU_talk_UTH_2026.pdf)**

## The core

<p align="center"><img src="docs/images/pipeline.png" alt="The ChrisPU pipeline: fetch 1, fetch 2, decode, rename, dispatch, then three issue paths for integer, memory and store data" width="100%"></p>

- **Front end:** fetches 2 instructions per cycle from a 32 KB, 2-way instruction cache. A small BTB and counter
  table answer in the same cycle as the PC, so a taken branch costs no bubble. A larger BTB and a tournament predictor
  (bimodal, gshare and a chooser) check that guess one cycle later. Predecode and an 8-entry return address stack
  handle calls and returns.
- **Rename:** 64 physical registers, a register alias table and a free list. Each unresolved branch gets one of
  4 branch tags, with its own copy of the rename state, so a misprediction is repaired in a single cycle and only the
  younger instructions are squashed.
- **Out-of-order back end:** a 32-entry reorder buffer, separate issue queues for integer, address and store-data
  operations, two ALUs, a multiply/divide unit and an address-generation unit. Up to 2 instructions commit per cycle,
  in program order.
- **Load/store unit:** 8-entry load and store queues. Loads run out of order and are checked against every older
  store: a matching store forwards its data straight from the store queue, and a load never runs ahead of a store
  whose address is still unknown. Stores write memory only after they commit.

| Structure | Size |
|---|---|
| Fetch, issue, commit width | 2 |
| Instruction cache | 32 KB, 2-way, 64 B lines |
| Fast / main BTB | 64 / 1024 sets |
| Return address stack | 8 entries |
| Reorder buffer | 32 entries |
| Physical registers | 64 |
| Branch tags | 4 |
| Issue queues (int / address / data) | 16 / 16 / 8 |
| Load / store queue | 8 / 8 |

## The system

<p align="center">
  <img src="docs/images/core_overview.png" alt="Block diagram of the core: front end, out-of-order core and load/store unit" width="45%">
  &nbsp;
  <img src="docs/images/soc.png" alt="Block diagram of the SoC on the Zynq: ARM processor and DDR in the PS, ChrisPU and the video path in the PL" width="45%">
</p>

The ARM processor on the Zynq boots from the SD card, programs the FPGA, loads the program into DDR and starts the
core. ChrisPU fetches through its instruction cache and reaches DDR through the PS high-performance ports. The video
path reads an indexed-colour frame buffer from DDR, scales it 2× and sends it to the board's HDMI transmitter.
A menu running on the core starts Doom, Tetris, CoreMark and the test programs, and a push button returns to it.

## Results

Measured on the board at 100 MHz, unless noted.

| | |
|---|---|
| Doom | 30 fps on average over its built-in demo (22 to 53 fps) |
| CoreMark | 1.37 CoreMark/MHz on the board (loads and stores go uncached to DDR) |
| CoreMark, ideal data cache | 4.19 CoreMark/MHz in simulation (`-O2`) |
| FPGA resources (whole SoC) | 24,989 LUTs (47%), 18,034 flip-flops (17%), 18.5 BRAM tiles, 4 DSPs |
| Timing | 100 MHz, worst slack +0.003 ns |

The main limit today is memory: without a data cache, every load waits about 21 cycles for DDR. A data cache is
being integrated.

## Verification

Every retired instruction is compared against [Spike](https://github.com/riscv-software-src/riscv-isa-sim), the
RISC-V reference simulator: program counter, instruction, register result, memory address and store data. The
flow runs the riscv-tests, random programs from a generator with 12 profiles (dependency chains, branches,
store-to-load forwarding, wrong-path memory operations and more), and 41 SystemVerilog assertions on the rename and
recovery state. A "hostile" memory model adds random misses, NACKs and stalls.

```bash
make -C verif all-checks
```

Details in [`verif/README.md`](verif/README.md).

## Repository

| Folder | What is in it |
|---|---|
| [`hardware/rtl/`](hardware/rtl) | the core: front end and branch predictors, rename, issue, execute, LSU, ROB; plus the video path |
| [`hardware/bd/`](hardware/bd), [`hardware/constraints/`](hardware/constraints) | the Vivado block design and the ZedBoard pin constraints |
| [`hardware/create_project.tcl`](hardware/create_project.tcl) | creates the Vivado project |
| [`firmware/`](firmware) | the ARM boot firmware: reads the SD card, programs the FPGA, loads and starts programs |
| [`software/`](software) | programs for the core: the menu, Doom port, Tetris, CoreMark port, test programs |
| [`sdcard/`](sdcard) | the SD card manifest, [how it boots](sdcard/README.txt) and [how to play](sdcard/HOW_TO_PLAY.md) |
| [`verif/`](verif) | verification against Spike: RVFI trace, random programs, assertions, coverage |
| [`docs/`](docs) | the report, the talk slides and the images |

## Building it

Tools: Vivado 2021.1, a RISC-V GCC (`riscv64-elf-gcc` with rv32 multilib), and Docker for the ARM firmware toolchain
and `bootgen`.

1. **Hardware.** `vivado -mode batch -source hardware/create_project.tcl`, then run synthesis, implementation and
   bitstream generation in the project it creates (`hardware/ChrisPU_Soc/`).
2. **Firmware.** `cd firmware && make image && make`, then
   `firmware/make_boot.sh path/to/system_wrapper.bit`. This writes `build/BOOT.BIN` and `build/system.bit.bin`.
3. **Programs.** Each one has a build script in its folder, for example `software/menu/build_menu.sh`.
   - CoreMark: `COREMARK_SRC=<EEMBC coremark folder> software/coremark/build_coremark.sh`
   - Doom: `REF=<folder> software/doom/build_doom.sh`, where the folder holds
     [doomgeneric](https://github.com/ozkl/doomgeneric), the shareware `doom1.wad` and newlib headers
     (see [`software/doom/README.txt`](software/doom/README.txt)). Neither is included here.
4. **SD card.** `firmware/make_sdcard.sh` collects everything in `sdcard/out/`. Copy it to a FAT32 card, set the boot
   jumpers to SD and power the board. See [`sdcard/README.txt`](sdcard/README.txt).

## Team

Christos Mountakis ([@chrismountakis](https://github.com/chrismountakis)) and Christos Tzefronis, Department of
Electrical and Computer Engineering, University of Thessaly. Supervisor: Dr. Nikolaos Bellas.

## Third-party code

| Path | From | License |
|---|---|---|
| `firmware/vendor/` | Xilinx standalone drivers (SD, UART, I²C, BSP) | MIT |
| `firmware/vendor/xilffs/` | FatFs by ChaN, as shipped by Xilinx | FatFs license (BSD-style) |
| `software/menu/spleen-8x16.bdf`, `font.h` | [Spleen](https://github.com/fcambus/spleen) font by Frederic Cambus | BSD 2-clause (`SPLEEN_LICENSE.txt`) |
| `verif/sw/riscv-tests/` | [riscv-tests](https://github.com/riscv-software-src/riscv-tests) (submodule) | BSD 3-clause |

Doom itself is not in this repository. The port in `software/doom/` builds against
[doomgeneric](https://github.com/ozkl/doomgeneric) (GPL-2.0), so a Doom binary built from it is covered by the GPL.

## License

Our own code is under the MIT license, see [LICENSE](LICENSE).
