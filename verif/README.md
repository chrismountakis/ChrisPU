# ChrisPU verification

The core is checked against [Spike](https://github.com/riscv-software-src/riscv-isa-sim), the RISC-V reference
simulator. Verilator builds the core with an RVFI tap that records every retired instruction, and each record is
compared with Spike's commit log: pc, instruction, destination register and value, memory address and store data.
On top of that, 41 SystemVerilog assertions watch the rename and recovery state while the programs run.

None of this is used by the Vivado build: `hardware/create_project.tcl` does not reference `verif/`, and every hook in
the RTL is behind `ifdef RVFI`.

## Running it

From the repository root:

    make -C verif tools-check                 # Verilator, Spike, riscv64-elf-gcc, Python present?
    make -C verif all-checks SEEDS=300        # everything below, about 20 s

Or one at a time:

| Command | What it checks |
|---|---|
| `make -C verif cosim` | every riscv-test (rv32ui, rv32um) and the directed tests against Spike. `ARGS="rv32ui-lw"` filters |
| `make -C verif cosim-hostile` | the same, with a data memory that misses, NACKs and stalls at random |
| `make -C verif sva-check` | each assertion is clean on all workloads, and fires when its condition is forced false |
| `make -C verif regress SEEDS=1000` | random programs against Spike. Optional `PROFILE=mem_fwd START=0 LEN=200` |
| `make -C verif regress-hostile SEEDS=1000` | random programs with the hostile data memory |
| `make -C verif cov-build cov-regress cov-report` | RTL line, toggle and cover-property coverage |

A run passes when every retired instruction matches Spike and no assertion fires. Two riscv-tests are expected to fail
(`XFAIL`): `fence_i` (Zifencei is not implemented) and `ma_data` (misaligned accesses are not supported).

A failing random seed is kept in `verif/build/regress*/seed_<n>/` (the program, both logs and a report). Shrink it to a
minimal program with

    python3 verif/gen/shrink.py --seed N --profile P --sim verif/build/obj_cosim/VChrisPU

## How it works

- **RVFI tap** (`rvfi/rvfi_tap.sv`). A side table indexed by ROB slot collects each instruction's pc, encoding and
  operands as it moves through the pipeline, and emits a record when the ROB commits it. Operands are taken from the
  same register-file read the execution unit uses, so the record shows what the core really computed.
- **Same binary on both sides.** Spike has no RAM at address 0, so the tests are linked at `0x80000000` and the core is
  built with `CHRISPU_ENTRY=32'h80000000`. Then `auipc`, `jal` and `jalr` need no address translation in the
  comparison.
- **Random programs** (`gen/gen_prog.py`). They are terminating by construction. Profiles: `mixed`, `dep_chain`,
  `waw_war`, `branchy`, `jumpy`, `muldiv`, `div_stress`, `fence`, and the memory profiles `memory`, `mem_fwd`
  (store-to-load forwarding cases), `mem_dep` (stores with late addresses, pointer chasing) and `mem_branch`
  (loads and stores on mispredicted paths).
- **Assertions** (`sva/chrispu_sva.sv`, bound to the RTL, which is left unchanged). They cover the free list, RAT,
  register accounting, branch tags, ROB, decode queue, divider, write-back ports and commit, plus end-of-program checks
  that the speculative state equals the committed state. Verilator only accepts simple implications, so the assertions
  run in simulation only.
- **Harness checks** (`cosim/tb_main.cpp`). The run fails if nothing retires for 1000 cycles, or if anything retires
  after the halt.
- **Directed tests** (`tests/directed/`): halt, fences around dependent operations, divider stress, indirect jumps and
  return-address-stack stress.

## Files

| Path | What it is |
|---|---|
| `Makefile` | the entry points above |
| `rtl.f` | RTL compile order |
| `rvfi/` | RVFI tap |
| `cosim/` | Verilator harness, test builder, Spike comparison |
| `gen/` | random program generator, regression runner, functional coverage, coverage report, shrinker |
| `sva/` | assertions and the checker that forces each one to fire |
| `models/` | the hostile data memory used by the `*-hostile` targets |
| `board/` | a whole-board simulation (core, memory map and I/O registers) for running the real programs |
| `tests/directed/` | hand-written assembly tests |
| `sw/` | riscv-tests (git submodule) and the environment that builds them for ChrisPU |

## Getting Spike

Spike is not included. Build it once into `verif/build/spike`:

    git clone https://github.com/riscv-software-src/riscv-isa-sim verif/third_party/riscv-isa-sim
    cd verif/third_party/riscv-isa-sim && mkdir build && cd build
    ../configure --prefix=$PWD/../../../build/spike CFLAGS="-O2" CXXFLAGS="-O2"
    make -j8 && make install

On macOS, add `--with-boost=$(brew --prefix boost)` to `configure` (and `brew install dtc boost` first).
The riscv-tests come in as a submodule: `git submodule update --init verif/sw/riscv-tests`.

## Known limitation

A load whose destination is `x0` makes the LSU wake physical register 0, which the assertion `a_wake_not_p0` rejects.
The generator avoids such loads unless `CHRISPU_LD_X0=1` is set.
