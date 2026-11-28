# ChrisPU verification

## Quick start (2 Nov 2026)
Run everything from the repository root. The riscv-tests sources live in `verif/sw`, Spike is `build/spike` (symlink).

    make -C verif tools-check                 # verilator, spike, riscv64-elf-gcc, python3 present?
    make -C verif all-checks SEEDS=300        # the lot, about 20 s: riscv-tests, assertions, random programs, hostile cache

Or one at a time:

    make -C verif cosim                       # riscv-tests vs Spike (plain 1-cycle cache). ARGS="rv32ui-lw" to filter
    make -C verif cosim-hostile               # same with the hostile cache (misses, NACKs, back-pressure, random init)
    make -C verif sva-check                   # the 41 assertions: clean, and each fires when forced
    make -C verif regress SEEDS=1000          # random programs vs Spike. PROFILE=mem_fwd START=0 LEN=200 optional
    make -C verif regress-hostile SEEDS=1000  # same with the hostile cache
    make -C verif cov-build cov-regress cov-report   # RTL line/toggle coverage

A failing random seed is kept in `verif/build/regress*/seed_<n>/` (prog.S, both logs, report.txt). Shrink it with
`python3 verif/gen/shrink.py --seed N --profile P --sim verif/build/obj_cosim/VChrisPU`.
Pass = every retired instruction matches Spike (pc, instruction, register value, memory address, store data) and no
assertion fired. `XFAIL` = a test ChrisPU is known not to pass (fence_i, ma_data).
Profiles: mixed dep_chain waw_war branchy jumpy muldiv div_stress fence memory mem_fwd mem_dep mem_branch.
After any RTL change run `all-checks`.

Everything here is outside `create_project.tcl`, so the Vivado build is unchanged.

    make -C verif tools-check     # lists every tool and its version
    make -C verif rvfi-test       # all riscv-tests through the RVFI build + self-checks
    make -C verif cosim           # ChrisPU vs Spike on every riscv-test + the directed tests
    make -C verif sva-check       # every assertion: clean on all workloads AND fires when forced
    make -C verif regress SEEDS=3000         # random programs vs Spike (SVA assertions active)
    make -C verif cov-build cov-regress cov-report   # RTL line/toggle + cover-property coverage
    python3 verif/gen/shrink.py --seed N --profile P --sim <simulator>   # minimise a failing program

## Layout
    rvfi/      RVFI commit-trace tap (Stage 1)
    cosim/     Verilator harness + Spike comparison (Stage 2)
    sva/       SVA bind modules (Stage 3)
    gen/       random program generator, regression (Stage 4)
    tests/directed/  hand-written assembly tests (halt, fences, divider stress), run through Spike
    uvm/       UVM environment (Stage 7, not started)
    third_party/  riscv-dv, riscv-isa-sim sources (git-ignored)
    build/        built tools, e.g. build/spike (git-ignored)

## Tools (Stage 0)
Installed with Homebrew: dtc, boost (Spike build dependencies). Verilator and the RISC-V toolchain were
already present. Spike was built from source (`third_party/riscv-isa-sim`, installed to `build/spike`).
Formal tools (yosys, sby, yices2, z3, sv2v) were installed for an abandoned formal attempt (see below);
nothing in the flow uses them.

Getting Spike: clone https://github.com/riscv-software-src/riscv-isa-sim into `verif/third_party/riscv-isa-sim` (not included here), then:

    cd verif/third_party/riscv-isa-sim && git submodule update --init --depth 1
    mkdir -p build && cd build
    ../configure --prefix=$PWD/../../../build/spike --with-boost=$(brew --prefix boost) \
                 CFLAGS="-O2 -Wno-error" CXXFLAGS="-O2 -Wno-error"
    make -j8 && make install

## Findings that shape the next stages
1. **Halt convention.** The ChrisPU tests end on an all-zero word (`.word 0`, an illegal
   instruction) at the `pass`/`fail` labels. Spike would trap there, so the comparer must
   stop at the first commit whose instruction is 0 and treat it as "done".
   Pass/fail is read from x31 (t6 = -1 means fail in the `fail` stub).
2. **Spike cannot have RAM at address 0.** Its debug module occupies [0, 0x1000) and there is no
   flag to turn it off. Plan: link a second copy of each test at 0x80000000
   (same sources, `-T` a copy of `env/link.ld` with the base changed) and have the comparer
   subtract 0x80000000 from Spike PCs. Run Spike with `--pc=0x80000000` to skip its boot ROM.
   Verified: `spike --isa=rv32im -m0x80000000:0x100000 --pc=0x80000000 --log-commits test.elf`.
   Caveat: code that depends on absolute addresses (none in rv32ui/um without an LSU) would differ.
3. `timeout` is not installed on this Mac; use `spike --instructions=N` or Python subprocess timeouts.

## Stage 1: RVFI tap (done)
RVFI = one record per retired instruction (pc, insn, rs1/rs2 + values, rd + value, next pc).
Everything is behind `ifdef RVFI`; with it undefined the preprocessed RTL is identical to the
original (checked by diffing `verilator -E` output after removing line markers).

RTL changes (all under `ifdef RVFI`):
- `constants.sv`: `uop_t` gets `insn` (raw instruction word)
- `decode.sv`: fills `insn`
- `exu/int_exu_top.sv`: two probe outputs, `rvfi_rrd_live` and `rvfi_rrd_rob_idx`
- `cpu.sv`: flat RVFI ports (2 channels, riscv-formal layout) and the `rvfi_tap` instance
New: `rvfi/rvfi_tap.sv` keeps a side table per ROB slot (pc, insn, rs numbers at dispatch;
rs values at register read; real next pc from the branch unit) and reads it at ROB head+lane.

How operands are captured: at the RRD stage, from the same PRF read data the EXU latches,
so RVFI reports what the core actually used. Whether that equals the architectural value is
what the Spike comparison (Stage 2) decides.

Results on the 50 riscv-tests binaries: 38 PASS, 10 UNSUPP, 2 NOHALT. The 12 non-passing
ones all need the LSU (lb/lh/lw/sb/sh/sw, ld_st, st_ld, ma_data, fence_i). `rv32ui-simple`
passes with 0 retires because its first word is the halt.

Known limits of this stage:
- The halting instruction never commits, so it has no RVFI record. The end of a program is
  `done_flag`/`illegal_flag`.
- No LSU: `mem_*` fields are 0 and `rvfi_trap` is always 0.
- `check_rvfi.py` proves the record is self-consistent (pc chain, order, register numbers,
  shadow-register replay). It does not prove `rd_wdata` is correct: that is Spike.

## Stage 2: Spike co-simulation (done)
`make -C verif cosim` builds the tests at 0x80000000 (`cosim/build_tests.py`), builds ChrisPU
with `+define+RVFI +define+CHRISPU_ENTRY=32'h80000000`, runs each test on ChrisPU (retire log) and
on Spike (`--log-commits`), and compares pc, instruction word, destination register and value.
The same ELF runs on both sides, so auipc/jal/jalr need no address rebasing.

RTL change: `ENTRY_POINT` in `constants.sv` can be overridden by `CHRISPU_ENTRY`; the default is
unchanged (default-build preprocessed RTL still diffs identical to the baseline).

Result: 38 PASS (identical streams), 12 SKIP, 0 FAIL. SKIP = the DUT cannot finish the test
without an LSU, but every instruction it did retire matches Spike. `rv32ui-simple` has 0
instructions (its first word is the halt).

What this stage can and cannot tell you:
- On the riscv-tests, the tests' own self-checks also catch these four bugs (the program ends in
  its fail stub, `x31=-1`; `run_rvfi.py` now reports that). Spike adds the exact first-bad
  instruction and value, and it works on programs with no self-check, which is what Stage 4's
  random programs are.
- A clean sweep on directed tests is expected for a core that already passes riscv-tests. The
  bug-finding power comes with random programs (Stage 4).
- Memory ops are not compared yet (no LSU).
- A wrong branch direction shows up one retire later, as a pc mismatch on the next instruction.

## Stage 3: SVA assertions (done)
`sva/chrispu_sva.sv`: 41 concurrent assertions and 25 covers, `bind`-attached (RTL untouched), compiled
into every simulator build (`+define+SVA --assert --no-timing`). Free list, RAT, register accounting,
branch tags, ROB, decode queue, divider, writeback port, PRF, commit; plus end-of-program checks
(speculative == committed state). Verilator accepts only boolean `|->`/`|=>` properties (no `##`,
no `[*n]`); stock Yosys cannot read concurrent SVA, so these are simulation-only.
Details, the list by name, and the false-positive story: FLOW.md Section 7.

## Stage 4: random programs, regression, coverage (done)
`gen/gen_prog.py` (7 profiles, self-contained statements, terminating by construction),
`gen/regress.py` (parallel, Spike comparison), `gen/fcov.py` (240 functional bins),
`gen/covreport.py` (RTL line/toggle, cover-property hits), `gen/shrink.py` (ddmin).

Result on the real core: 3000 programs / 2.37 M instructions, 0 mismatches, 0 hangs, 0 assertion
failures; functional coverage 240/240; RTL line coverage 95.2% (the 14 missing points are all
explained). No bug in ChrisPU was found.
## Ported from the old cocotb testbench (git/ChrisPU/tb)
The cocotb flow is frozen. What only it had was moved here so the Spike flow can replace it:
- Deadlock detection: the harness stops with `status=stuck` after 1000 cycles without a retire.
  `cosim.py` fails it, except when the core is stuck on a load/store (known: no LSU yet).
- "Nothing commits after the halt flag": the harness counts retires after `done_flag` rises
  (`late_commits` in the `# end` line, 50 cycles of drain); any non-zero count fails.
- Directed tests (`tests/directed/*.S`, built by `build_tests.py` as `directed-*`, compared with Spike):
  `halt_loop` (17 commits then halt), `fence_mix` (FENCEs around dependent ops, a divide and branches),
  `div_stress` (finite port of the LCG test: unlearnable branch, killed wrong-path DIV, divide by
  zero, INT_MIN/-1, two MUL chains contending with a DIVU). There is also a `fence` generator profile.
- Branch statistics: `make regress` prints branches executed and the taken percentage per profile.

## Checking the assertions (make sva-check)
`sva/check_sva.py` proves for each of the 41 assertions that it is clean on 77 workloads, and that it
fires when its required outcome is forced to false. A copy of `chrispu_sva.sv` gets a `+sva_force=N`
plusarg per assertion (the real file is not touched). If an assertion's trigger never occurs, the forced
run does not fire and the assertion is reported VACUOUS. Cover-property hit counts: `make cov-regress cov-report`.

## Stage 5 (riscv-formal): attempted, dropped
sv2v + Yosys + SymbiYosys were set up (wrapper, checks.cfg, 68 generated checks, a reduced-size core
with ROB/issue queue/decode queue of 4). Setup worked, but no check ever finished: `insn_addi` at depth
14 ran 15 minutes without an answer with Yices, and the abc bmc3 engine stopped on undefined bits.
Nothing was proved or disproved. The code and the reduced-size RTL hooks were removed. Whole-core formal
on a 2-wide out-of-order core is not the standard way to verify one; the flow relies on Spike
co-simulation, random programs, assertions and coverage instead.

## Migration to the LSU core (2 Nov 2026)
- RTL: the RVFI hooks (`ifdef RVFI`) were re-applied to `constants.sv` (insn field, `CHRISPU_ENTRY`), `decode.sv`,
  `exu/int_exu_top.sv`, `cpu.sv` and `lsu/dcache_stub.sv` (preloads the data memory from `+dmem=`). Checked: the
  preprocessed RTL without the defines is identical to the RTL before the hooks (0 diff lines).
- `rvfi_tap.sv` now records the memory address (at AGEN, by ROB slot) and the store data (at DGEN, by STQ slot),
  and fills mem_addr, rmask, wmask, rdata and wdata at commit. rs1 of loads/stores is address minus immediate.
- `tb_main.cpp` writes the program image to a hex file for the data memory, and logs five more columns.
- `cosim.py` compares memory address and store data against Spike's `mem` commit lines, no longer skips tests that
  deadlock on a load/store, and reports `XFAIL`/`XPASS` for the two known-unsupported tests (fence_i, ma_data).
- Result: all 51 other riscv-tests (including lb/lh/lw/sb/sh/sw/ld_st/st_ld) match Spike, 41 assertions are clean and
  fire when forced, 400 random integer programs match. Still to do: a load/store profile in the generator, memory bins
  in the functional coverage.

### Memory profiles (2 Nov 2026)
`gen/gen_prog.py` has four load/store profiles. They work on a 256-byte buffer `dbuf` in `.data` (random words per seed),
reached through a reserved base register, mostly on 8 hot words so that accesses alias often. All accesses are naturally aligned.
| Profile | What it does |
|---|---|
| `memory` | broad mix of loads and stores, every size and offset |
| `mem_fwd` | store, 0-3 instructions, load: same address and size, load inside the store, load covering the store, other bytes of the same word, other word; also stores to different bytes followed by a word load |
| `mem_dep` | stores whose address comes from a mul/div chain (older store with unknown address), pointer chasing (a load's data is the next address), stores of x0 |
| `mem_branch` | branchy code with loads and stores on both sides, so wrong-path memory ops are squashed |
Memory ops are also dropped into the skipped blocks of branches and jals in these profiles. After the halt word the generator pads with
halt words so fetch never decodes the data buffer. `regress.py` rejects a program whose buffer falls outside the 16 KB data memory.
Functional coverage has memory bins (`mem.*`): store-to-load relation x distance, byte/half offsets, store of x0, load with no recent store.

Known finding: a load whose destination is x0 makes the LSU wake p0 (and write it on the CDB), which `a_wake_not_p0` rejects
(100 of 100 `mem_fwd` seeds fail with `CHRISPU_LD_X0=1`). The generator avoids it unless `CHRISPU_LD_X0=1` is set.
