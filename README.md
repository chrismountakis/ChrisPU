# ChrisPU

A 2-wide superscalar, out-of-order RISC-V core (RV32IM) written in SystemVerilog, running on a Zynq-7020 FPGA (ZedBoard) at 100 MHz.

## Microarchitecture

| | |
| --- | --- |
| Width | 2-wide fetch, decode, rename, dispatch and commit |
| Branch prediction | gshare (8-bit global history, 256 counters) + 1024-entry direct-mapped BTB |
| Renaming | RAT, free list and busy table over 64 physical registers; branch masks for up to 4 in-flight branches |
| Issue | 16-entry integer issue queue, 2 issue ports |
| Execution | 2 ALUs, branch unit, pipelined multiplier, iterative divider (2 quotient bits/cycle) |
| Commit | 32-entry reorder buffer, misprediction recovery by rollback |

Design notes from the earlier single-issue version are in [`docs/ChrisPU_Out_Of_Order_core.pdf`](docs/ChrisPU_Out_Of_Order_core.pdf).

**Status:** the load/store unit is currently being integrated. Until then, programs run from instruction BRAM and commits are written to a trace BRAM that the Zynq PS reads back.

## Repository layout

```
rtl/                 CPU sources (one tree for simulation and synthesis)
  frontend/          fetch, predecode, gshare + BTB
  rename/            RAT, free list, busy table, branch masks
  issue/             integer issue queue, issue unit
  exu/               register read, ALU, MUL, DIV
bd/system.tcl        Vivado block design: Zynq PS, BRAMs, AXI BRAM controllers, GPIO, ILA
create_project.tcl   rebuilds the Vivado project
tb/                  cocotb testbenches + Python golden model
sw/                  riscv-tests build (submodule + bare-metal env), Zynq PS trace reader
docs/                old design notes (single issue version)
```

## Build on the FPGA

Tested with Vivado 2021.1.

```
vivado -mode batch -source create_project.tcl
```

or in the GUI: Tools > Run Tcl Script > `create_project.tcl`. This creates `ChrisPU_Soc/` in the repo root. Then run synthesis and implementation. Sources are referenced from `rtl/`.

## Simulate

Needs Verilator, cocotb and a RISC-V GCC (`riscv64-elf-gcc`).

```
git submodule update --init
cd tb
make        # 10 directed tests, checked against the golden model
make isa    # official riscv-tests (rv32ui, rv32um)
```

## Test results

- Directed tests: 10/10 pass (dependency chains, random branch mixes, MUL/DIV stress, JAL, FENCE, halt).
- riscv-tests: all 38 integer, branch, jump, LUI/AUIPC and multiply/divide tests pass. The remaining load/store tests wait on the LSU.

## Authors
- **Christos Mountakis** (cmountakis at uth dot gr)
- **Christos Tzefronis** (ctzefronis at uth dot gr)
