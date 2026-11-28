# ChrisPU verification flow: what was built and why

This document explains, in order, everything that was done to set up the verification flow
(Stages 0 to 4 plus the cocotb port), what every file is for, how the pieces fit together, what the
results do and do not prove, and what you should be able to explain in an interview.
It is extended after each stage. Short command reference: `verif/README.md`.

Status: Stage 0 (tools), 1 (RVFI tap), 2 (Spike co-simulation), 3 (SVA) and 4 (random programs,
regression, coverage, shrinker) are done.
Stage 5 (riscv-formal) was attempted and dropped, see section 15. Stages 6-7 (LSU, UVM) are planned.
The old cocotb testbench's unique checks were ported (section 16) and the SVA are checked fully (7.7).

---------------------------------------------------------------------------------------------

## 1. The idea in one page

A CPU is correct when, for every program, it ends up doing exactly what the RISC-V
specification says: same instructions executed in the same order, same register values written.
ChrisPU is out-of-order, so internally it executes instructions in a scrambled order, predicts
branches, throws work away, and renames registers. None of that may be visible. The only
place the "architectural" view is visible is **commit**: the reorder buffer (ROB) retires
instructions in program order, up to 2 per cycle.

So the verification flow is:

1. **Observe commit precisely.** Add a read-only "tap" that reports, for every retired
   instruction, what it was and what it did (Stage 1, the RVFI interface).
2. **Compare that to an independent reference.** Run the same program on Spike, the standard
   RISC-V reference simulator, and compare the two streams instruction by instruction (Stage 2).
3. **Feed it many programs** (Stage 4), **add built-in rules that must always hold** inside the
   design (SVA assertions, Stage 3), and **prove properties for all inputs** with formal
   verification (Stage 5).

```
                       same ELF (linked at 0x80000000)
                   +---------------+------------------+
                   |                                  |
             ChrisPU (Verilator,              Spike (reference ISS,
             +define+RVFI)                     --log-commits)
                   |                                  |
        rvfi_tap -> retire log                  commit log
        (pc, insn, rd, value, ...)              (pc, insn, rd, value)
                   |                                  |
                   +--------------+-------------------+
                                  |
                              cosim.py
                       first difference + context
```

---------------------------------------------------------------------------------------------

## 2. Vocabulary

| Term | Meaning here |
|---|---|
| **DUT** | "Design under test": ChrisPU. |
| **Reference model / ISS** | A simulator that executes the ISA with no pipeline. Spike is the standard one. |
| **Commit / retire** | The moment an instruction becomes architecturally final (ROB head, in order). |
| **RVFI** | RISC-V Formal Interface: a standard bundle of signals, one record per retired instruction (pc, instruction, source regs and values, destination reg and value, next pc, memory access). Used by riscv-formal and by many co-simulation setups. |
| **Co-simulation** | Running the DUT and a reference on the same program and comparing results. |
| **Directed test** | A hand-written program with built-in expected results (riscv-tests). |
| **SVA** | SystemVerilog Assertions: properties that must hold during simulation or formal proof. |
| **bind** | An SV construct that attaches a checker module to a design module without editing it. |
| **Verilator** | Compiles RTL to C++ for fast simulation. A C++ harness drives it. |
| **ELF / .bin** | Compiled program. The .bin is a flat image of the ELF's contents. |

---------------------------------------------------------------------------------------------

## 3. Safety rules followed

- All hooks are behind `ifdef RVFI` / `ifdef CHRISPU_ENTRY`. Proven (Section 6.1): with both
  defines off, the preprocessed RTL is identical to the baseline apart from whitespace and line
  markers. The Vivado project script does not reference `verif/`.
- The existing cocotb testbench in `git/ChrisPU/tb` was left alone and was not re-run on the
  edited RTL (the identical-preprocess check is the evidence that default behaviour is unchanged).
- I could not run Vivado here, so "synthesis is unaffected" rests on that preprocess check, not
  on a Vivado run. Do one real synthesis before you rely on it.

---------------------------------------------------------------------------------------------

## 4. Stage 0: tools and layout

### What was installed and why
| Tool | How | Used for |
|---|---|---|
| Verilator 5.046 | already installed | fast RTL simulation with a C++ harness |
| Yosys 0.70, SymbiYosys (`sby`) 0.70 | `brew install yosys sby` | formal verification (Stage 5) |
| Yices 2.7.0, Z3 5.3.1 | `brew install yices2 z3` | SMT solvers used by SymbiYosys |
| dtc, boost | `brew install dtc boost` | build dependencies of Spike |
| Spike 1.1.1-dev | built from source into `verif/build/spike` | the reference model |
| riscv64-elf-gcc 16.2 | already installed | compiling the test programs |
| riscv-formal, riscv-dv | `git clone --depth 1` into `verif/third_party/` | formal flow (Stage 5), random program generator option (Stage 4) |

### Things that went wrong, and the fixes
1. **Homebrew's `spike` is the LEGO SPIKE education app**, not the RISC-V simulator. It was not
   installed. Spike has to be built from `riscv-software-src/riscv-isa-sim`.
2. The shallow clone left the SoftFloat submodule empty, so a header symlink dangled.
   Fix: `git submodule update --init --depth 1`.
3. The newer Apple clang rejects a warning in SoftFloat under `-Werror`.
   Fix: configure with `CFLAGS="-O2 -Wno-error" CXXFLAGS="-O2 -Wno-error"` (third-party code only).
4. `boost` is needed for the Spike build. `boolector` is not in Homebrew; SymbiYosys will use
   Yices/Z3 instead.
5. This Mac has no `timeout` command; scripts use Python subprocess timeouts and Spike's own
   `--instructions` limit.

### Layout created
```
verif/
  Makefile        entry points (tools-check, rvfi-*, cosim*, tests)
  rtl.f           RTL compile order (same order as tb/Makefile)
  README.md       short command reference
  FLOW.md         this file
  rvfi/           the RVFI tap (Stage 1)
  cosim/          harness, checkers, Spike comparison (Stages 1-2)
  sva/ gen/ formal/ uvm/    empty, for later stages
  third_party/    riscv-isa-sim, riscv-formal, riscv-dv sources (git-ignored, 2.4 GB)
  build/          built tools, simulators, logs (git-ignored)
```
`make -C verif tools-check` lists every tool with its version and exits non-zero if one is missing.

### Two findings from Stage 0 that shaped the later stages
- **The tests end on an all-zero word**, which the decoder treats as an illegal instruction used
  as the "halt" marker. The pass/fail verdict is in `x31`: the fail stub sets `x31 = -1`
  (and `gp` holds the failing case number). See `verif/sw/env/riscv_test.h`.
- **Spike cannot have RAM at address 0.** Its debug module occupies `[0, 0x1000)` and there is no
  flag to remove it. ChrisPU's tests are linked at 0. Section 6 explains how that was resolved.

---------------------------------------------------------------------------------------------

## 5. Stage 1: the RVFI tap

### 5.1 The problem
To compare against a reference you need to see, for each retired instruction, its PC, its
encoding, the destination register and the value written. ChrisPU's ROB does not keep most of
that: it stores the destination register number, a result, and some flags. The PC was
deliberately removed from the ROB to save area (there is a comment about 4k flip-flops), and
the instruction word is not stored anywhere after decode. The existing "trace" on `dmem_*` packs
`{lrd, cycle, exec_cycle, result[10:0]}` into 32 bits, so it truncates results to 11 bits.

### 5.2 The design: a side table indexed by ROB slot
Rather than widen the ROB (which would change the real design), a separate module,
`verif/rvfi/rvfi_tap.sv`, keeps a table with one entry per ROB slot (32 slots) and fills it in as
the instruction moves through the pipeline:

| When | What is recorded | Where it comes from |
|---|---|---|
| Dispatch (instruction enters the ROB) | pc, raw instruction, rs1/rs2 numbers, default next pc (`pc+4`, or `pc+imm` for JAL) | the uop being dispatched |
| Register read (RRD stage) | the actual rs1 and rs2 values (forced to 0 when the register number is x0) | the PRF read data, the same signal the execution unit latches |
| Branch resolve | the real next pc of conditional branches and JALR | `brupdate.target` with `brupdate.rob_idx` |
| Commit (ROB head, both lanes) | read the table at `rob_head + lane`, add rd number from `com_uop.lrd` and the value from `com_result` | ROB commit outputs |

Why this works: ROB slots are reused only after commit or kill, and the tap uses exactly the
same slot index arithmetic as the ROB (`rob_tail_idx + lane` at dispatch, `rob_head_idx + lane`
at commit) and the same gating (`!rollback` at dispatch; the same "will execute" condition as
`exe_valid` at register read). Dispatch always precedes register read, which precedes branch
resolve, which precedes commit.

Output layout: flat vectors in the riscv-formal convention, 2 channels (one per commit lane).
`rvfi_order` counts retired instructions; lane 1 is `order+1` of lane 0. `rd_wdata` is forced to
0 for x0. `rvfi_mode=3`, `rvfi_ixl=1`. `mem_*` and `trap` are 0 (no LSU yet).

### 5.3 Changes to your RTL (all behind `ifdef RVFI`)
`git diff b78c3a5 -- rtl`: 4 files, 105 lines added, 0 removed.

| File | Change | Why |
|---|---|---|
| `constants.sv` | `uop_t` gets `insn` (the raw 32-bit word) | the instruction word must travel from decode to dispatch; `uop_t` is copied whole everywhere (the issue queue uses `$bits(uop_t)`), so one field is enough |
| `decode.sv` | `raw_uop[i].insn = fetch_inst[i]` | fills it |
| `exu/int_exu_top.sv` | two probe outputs `rvfi_rrd_live`, `rvfi_rrd_rob_idx` | tells the tap which register-read lanes hold a uop that will actually execute, and its ROB index. Explicit ports rather than hierarchical references, because Yosys (formal) cannot resolve hierarchical references |
| `cpu.sv` | the RVFI output ports and the `rvfi_tap` instance, plus wires to the probe | exposes RVFI at the top level |
| `constants.sv` (Stage 2) | `ENTRY_POINT` can be overridden by `CHRISPU_ENTRY` | see Section 6 |

### 5.4 The Verilator harness (`cosim/tb_main.cpp`)
A C++ program that drives the compiled model:
- loads a flat binary into a word array (zero beyond the image, so running off the end hits the halt word);
- models the instruction BRAM exactly like `tb/test_isa.py`: the address the core drives is
  sampled at the clock edge and the 64-bit packet `{mem[a+4], mem[a]}` is presented after it
  (one-cycle latency);
- resets for 3 cycles, idles 1, then sets `en`;
- **samples RVFI just before each rising edge** (after the falling-edge evaluation settles),
  because RVFI is combinational on the ROB state and the ROB consumes the commit at that edge;
- writes one line per retired instruction, then a footer `# end status=<done|illegal|timeout>`.

Log line: `order pc insn rs1 rs1_val rs2 rs2_val rd rd_val next_pc` (hex).

### 5.5 Self-consistency checks (`cosim/check_rvfi.py`)
No reference model needed. For each retire it checks: order is contiguous from 0; first pc is the
entry point; the instruction equals the word in the binary at that pc; `pc_wdata` of instruction n
equals `pc_rdata` of n+1 (the program counter chain); the rs1/rs2/rd numbers match the encoding
(or are 0 when the opcode does not use them); a **shadow register file** rebuilt by replaying the
retired writes matches every `rs1_rdata`/`rs2_rdata` the tap captured; x0 is never written; and
the program's own verdict (`x31 == -1` means the test failed itself). A run that retires nothing
fails unless the program starts with the halt word.

These checks prove the *tap and the trace are coherent*. They do not prove the *values are
architecturally right* (a wrong but consistent result passes). That is Stage 2.

### 5.7 Result
50 riscv-test binaries: 38 pass all checks, 10 stop on an unimplemented encoding (`lb lbu lh lhu
sb sh fence_i ld_st st_ld ma_data`), 2 never finish (`lw sw`, which need the LSU). The 12 are all
load/store related; the tap is not the cause. `rv32ui-simple` has 0 instructions (its first
word is the halt), so it counts for nothing.
Example: `rv32ui-add` retires 424 instructions in 370 cycles (IPC about 1.15), so both commit
lanes are in use.

---------------------------------------------------------------------------------------------

## 6. Stage 2: Spike co-simulation

### 6.1 Why the same ELF at 0x80000000
Spike cannot map RAM at address 0, but the tests were linked at 0. The obvious fix, relinking for
Spike only and subtracting the base from Spike's addresses, is wrong: `auipc`, `jal` and `jalr`
produce *values* that depend on the PC, so those would differ by 0x80000000 and the comparison
would report false failures.
Instead the same ELF runs on both sides at `0x80000000`:
- `build_tests.py` compiles every `rv32ui`/`rv32um` test with the project's own linker script,
  changing only the start address;
- the core is built with `+define+CHRISPU_ENTRY=32'h80000000`, so its reset PC and the harness's
  memory base are the same. The override is an `ifdef` in `constants.sv`; the default
  (`32'h0`) is untouched.
- Re-checked after this change: with RVFI and CHRISPU_ENTRY off, the preprocessed RTL is identical
  to the baseline (2677 non-blank lines each, `diff` empty). How: `verilator -E` on every file,
  drop `` `line `` markers and blank lines, diff.

### 6.2 How Spike is run
`spike --isa=rv32im -m0x80000000:0x100000 --pc=0x80000000 --instructions=<N> --log-commits test.elf`
- `-m` gives it 1 MiB of RAM at the base; `--pc` skips Spike's boot ROM (which would add 5
  instructions the core never executes);
- `--log-commits` prints one line per retired instruction:
  `core 0: 3 0x80000004 (0x00000593) x11 0x00000000`
  (privilege, pc, instruction word, then the register write if any; Spike does not print writes to x0);
- `N` is the number of instructions the DUT retired plus 64. It only bounds Spike's run time: if
  the DUT stopped early, Spike produces extra commits and the length mismatch is reported.
- At the halt word Spike takes an illegal-instruction trap and stops logging commits, so the
  streams end at the same place and no special-casing is needed.

### 6.3 The comparison (`cosim/cosim.py`)
For each instruction, in order: pc, instruction word, destination register, destination value.
The first difference is reported with the previous 6 retires, disassembled by `spike-dasm`, with
both sides' values. Per-test result:
- **PASS**: identical streams of equal length.
- **FAIL**: first difference printed.
- **SKIP**: the DUT could not run the whole test (needs the LSU) but every instruction it did
  retire matches Spike.

### 6.4 Results
38 PASS, 12 SKIP, 0 FAIL on the clean core.

### 6.6 An error I made and corrected during this stage
While checking whether the Stage 1 self-checks also saw the SRA bug, my check ran the new
simulator without passing the base address. The core fetched from 0, hit zeros, halted at once,
and the checker said "PASS, 0 retires". That was a harness mismatch, not a result. Two fixes:
a run that retires nothing now fails unless the program really starts with the halt word, and
`run_rvfi.py`/`check_rvfi.py` take the base address.
The re-run then showed something more useful: the riscv-test's own self-check *does* detect the
SRA bug (the test jumps to its fail stub and halts after 13 instructions instead of 471), so the
checker now reads the program's own verdict from `x31`. Honest consequence: **on riscv-tests, the
tests' built-in checks catch the same simple bugs Spike does.** What Spike adds is the exact
first-bad instruction and value, and it works on programs with no built-in check, which is what
Stage 4's random programs are.

---------------------------------------------------------------------------------------------

## 7. Stage 3: SVA assertions

### 7.1 What SVA is and why it adds something the comparison cannot
Spike comparison only sees what retires: if a bug does not change an instruction's result, the
comparison cannot see it. Many real out-of-order bugs are like that: a physical register leaks,
a branch tag is never returned, an occupancy counter drifts. The core keeps working, correctly,
until it eventually runs out of the resource, and a short test never gets there. An *assertion* is
a rule about the design's internal state that must hold on every clock edge; it fires at the first
cycle the rule is broken, long before any result is wrong.

### 7.2 What was written (`verif/sva/chrispu_sva.sv`, 41 assertions + 25 covers)
All checkers are separate modules attached with `bind`, so the RTL is not edited. They exist only
with `+define+SVA` and `--assert`. Grouped by what they protect:

| Module (bound to) | Assertions (names are the ones that appear in failure messages) |
|---|---|
| free list | `a_p0_never_free`; `a_prealloc_taken` (a preallocated preg is out of the free vector and not p0); `a_no_double_alloc` (the two prealloc slots differ); `a_no_double_free` (a preg being freed at commit is not already free); `a_free_not_prealloc`; `a_com_free_count` (committed state always has exactly 32 free pregs: conservation) |
| RAT | `a_x0_is_p0`; `a_spec_injective` and `a_com_injective` (no two logical registers share a physical one); `a_mispredict_restores` (after a mispredict the speculative map equals the branch's snapshot) |
| rename (RAT + free list) | `a_com_partition` (every preg is either architecturally mapped or free, never both, never neither); `a_spec_not_free` |
| branch tags | `a_offered_tag_free`; `a_full_all_used`; `a_mispredict_masks` (a mispredict keeps only older tags); `a_resolve_frees` (a correct branch returns its tag) |
| ROB | `a_count_range`; `a_count_ptrs` (count matches tail - head); `a_commit_in_order`; `a_halt_blocks`; `a_no_overflow`; `a_mispredict_tail` |
| decode/rename queue | `a_count_range`; `a_no_underflow`; `a_no_overflow`; `a_ptrs_match` |
| divider | `a_no_accept_busy` (a divide is never handed to a busy divider); `a_wb_only_done`; `a_kill_to_idle` |
| execute | `a_wb_exclusive` (MUL and DIV never both drive the shared writeback port) |
| PRF | `a_p0_reads_zero` |
| top level | `a_cdb_not_p0` and `a_wake_not_p0` (nothing writes or wakes p0); `a_dispatch_order`; `a_done_sticky`; `a_done_no_commit` |
| end of program | `a_end_rat`, `a_end_no_leaked_pregs`, `a_end_no_leaked_tags`, `a_end_not_busy` (see 7.4) |

Every antecedent that matters also has a `cover property`, because an assertion whose condition
never occurs passes without checking anything ("vacuous").

### 7.3 What the tools allow (found by probing before writing)
- **Verilator 5.046** accepts concurrent SVA with inline `@(posedge clk) disable iff (rst)`,
  `|->`, `|=>`, `$past`, `$rose`, `$stable`, `$countones`, `cover property`, and `bind`.
  It does **not** accept `##N` delays inside implications, `[*N]` repetition, `##[m:n]` ranges, or
  sequence covers. So every property is written with boolean antecedents and consequents and the
  one-cycle `|=>` where a delay is needed. `--no-timing` is required.
- **Stock Yosys** cannot read concurrent SVA at all (`@` in a property is a syntax error; it also
  rejects `default clocking`). So these checkers run in simulation, in every regression; the formal
  flow (Stage 5) uses riscv-formal's own checks, which are plain `assert`s. This is a real limit
  and it is written here so nobody assumes the SVA is also proven formally.
- A failed assertion stops the run; the harness reports `# end status=assert` and the regression
  runner shows `ASSERTION <name> after N retires`.

### 7.4 End-of-program checks (and the mistake in the first version)
Once the halt marker reaches the ROB head and the pipeline has settled (4+ cycles), nothing may
still be in flight, so speculative state must equal committed state: same RAT, same free
registers (counting the two preallocated ones), no branch tags in use, no mapped register still
marked busy. This is the check that finds slow leaks. The harness keeps clocking 8 cycles after
`done_flag` so these assertions run (and any illegal late commit would show up as an extra
retire).
The first version fired on 10 of the 50 riscv-tests. Cause: those tests stop on an *unsupported
instruction in the middle of the program* (`lb`, `sb`, `fence.i`...). Younger instructions behind
it are already renamed and in flight, so speculative and committed state legitimately differ. The
property was wrong, not the core. It now applies only to a clean halt on the all-zero end
marker (`illegal_flag` low).

### 7.5 Subtleties worth knowing
- `com_free` (committed free list) is updated from the *delayed* commit (`com_en_q`), so it lags
  `com_rat` by one cycle. `a_com_partition` therefore compares against `com_rat` of the previous
  cycle. A naive version would fire for one cycle after every commit.
- `a_mispredict_restores` samples the snapshot into a helper register at the same edge instead of
  using `$past` on an unpacked array (not reliably supported).
- Exception `rollback` can never occur today (`rob_wb_exc` is hardwired to 0: no CSRs, no LSU
  faults), so the rollback covers are always zero. They are listed, not hidden.

### 7.6 Result on the clean core
No assertion fires in 3000 random programs or the 38 directed tests. All covers are hit except
the two rollback covers (unreachable by design).

### 7.7 Checking every assertion (`sva/check_sva.py`, `make sva-check`)
Passing is weak evidence for an assertion: it also passes if its trigger never happens. The check
makes three claims per assertion, and the last two come from one experiment.
1. CLEAN: no assertion fires on 77 workloads (24 random programs, the riscv-tests, the directed tests).
2. TRIGGERED: its antecedent is reached on those workloads.
3. FIRES: forcing its required outcome to false makes it report a failure naming itself.

How: the script rewrites a COPY of `chrispu_sva.sv`. `A |-> C` becomes `A |-> (sva_force == K ? 1'b0 : C)`
and an assertion with no antecedent `P` becomes `(sva_force == K ? 1'b0 : P)`. Every SVA module reads
`+sva_force=K` with `$value$plusargs`. The model is built once, then run once per assertion. If the
antecedent never occurs the forced run stays silent, which is reported as VACUOUS.
Result: 41 of 41 fire when forced, 0 vacuous, 0 fire under the wrong name, 0 fire unforced. The fire time
varies as it should (invariants at cycle 0, `a_resolve_frees` after 74 retires, `a_kill_to_idle` after 593,
`a_end_rat` on the last cycle of the program), so these are not firing trivially at reset.
Cover-property hit counts (`make cov-regress cov-report`, 600 seeds): 23 distinct covers, 21 hit
thousands of times, 2 never hit: `c_rollback` in the free list and the RAT. Exception rollback cannot
occur until the core has exceptions or an LSU, so the assertions gated by `!rollback` are only exercised
in their non-rollback branch. This is a known limit, not a pass.

---------------------------------------------------------------------------------------------

## 8. Stage 4: random programs, regression, coverage

### 8.1 The generator (`gen/gen_prog.py`)
Writes finite RV32IM assembly programs, deterministic from `--seed`. Design decisions:
- **Programs are lists of self-contained statements.** A statement (an ALU op, a branch with its
  skipped block, a `jal` over a block, an `auipc`+`jalr` pair, a bounded loop...) has private
  labels and only jumps inside itself or to its own end. Deleting any statement leaves a valid,
  terminating program. The shrinker relies on this.
- **Termination is by construction:** branches and jumps only go forward; loops have a counter in
  two reserved registers that ordinary instructions never write.
- **Registers are initialised** with edge values (0, 1, -1, INT_MIN, INT_MAX, patterns) and random
  words before the body, so no instruction reads an undefined register.
- **Only what ChrisPU implements:** RV32I ALU/branch/jump, LUI/AUIPC, FENCE, RV32M. No loads/stores
  yet, no CSRs, no ecall.
- **Profiles** bias the mix towards a hazard family. `nregs` (how many destination registers
  exist) and `p_dep` (probability a source is a recent destination) tune register reuse:

| Profile | Aims at |
|---|---|
| `mixed` | broad mix |
| `dep_chain` | long RAW chains on 4 registers: issue queue fills, wakeup/bypass paths |
| `waw_war` | 3 registers only: WAW/WAR everywhere, rename correctness |
| `branchy` | many branches and bounded loops of every branch type: predictor, mispredict recovery, branch masks |
| `jumpy` | JAL/JALR heavy: frontend redirects, link values; `jalr` preceded by every instruction class |
| `muldiv` | RV32M with edge-value operands (divide by zero, overflow, signs) |
| `div_stress` | divides, dependent branches, and squashes aimed at each divider state (8.3) |

### 8.2 Generator bugs found and fixed (all mine, none in ChrisPU)
1. **Backward branches** existed only as `bne`; `beq/blt/bge/bltu/bgeu` backward were never
   generated (found by the functional-coverage holes). Each now has its own terminating loop shape.
2. **`jalr` always followed an `auipc`**, so seven predecessor classes were never seen. It now has
   several shapes (after ALU/MUL/DIV/FENCE/JAL/branch, and `jalr`->`jalr`).
3. **A non-terminating program.** The `jalr jalr` pair let the first jump write its link into the
   register the second used as base, so the second jump landed elsewhere and looped. Spike also
   never halted on it, which proved the program, not the core, was at fault.

### 8.3 A measurement that changed the stimulus: reaching every divider state
The divider has four states (IDLE, BUSY, FIX, DONE). The coverage showed squashes landing in BUSY
only. The first guess was a longer dependent chain before the branch; a sweep showed that was
wrong: with an `addi` chain the squash lands in BUSY for every length from 2 to 39, because a long
chain fills the issue queue and delays the younger divide's dispatch until the branch is about to
resolve. A chain of **dependent multiplies** keeps queue usage low while taking a few cycles per link:
squash lands in BUSY for 1-7 muls, in FIX at exactly 8, in DONE at exactly 9. The `div_stress`
profile now uses a MUL chain of random length 1-12 before each aimed branch; FIX and DONE are
hit (140 and 330 times in 960 programs), where they were 0.

### 8.4 The regression runner (`gen/regress.py`)
Per seed: generate, assemble, run ChrisPU, run Spike, compare (pc, instruction, rd, 32-bit value),
compute functional coverage, delete the files if it passed. Seeds run in parallel (all cores).
A seed can end as: PASS; FAIL (mismatch, HANG, ILLEGAL, length difference, or ASSERTION <name>);
BADPROG (the program itself does not terminate: generator bug, reported separately and loudly).
3000 programs take about 35 seconds.
**A bug in my runner:** I first classified "ChrisPU never halted and
Spike (capped at N+64 instructions) also did not stop" as BADPROG. But Spike was only capped, so
every genuine ChrisPU hang looked like a bad program and silently disappeared from the failure
count. It now re-runs Spike with a 400000-instruction cap: if Spike halts on its own, ChrisPU
hung (FAIL); only if Spike also runs to the big cap is it BADPROG.

### 8.5 Shrinker (`gen/shrink.py`)
Delta debugging (ddmin) over the statements: delete groups, keep a deletion only if the program
still fails *the same way* (same assertion name, or same class of mismatch), so shrinking cannot
drift to a different bug. Example, planted bug "squashed divide keeps running", seed 6, 300
statements shrinks to 9 statements (60 trial runs):
```
  divu x18, x14, x18       # a divide
  beq  x18, x18, L12       # branch that depends on it
  <wrong-path ops>
L12:
  divu x14, x17, x14       # second divide
  ... 6 dependent ops
```

### 8.6 Coverage
Functional (`gen/fcov.py`, from the retire logs): 240 bins, all hit by the 3000-program run:
every instruction (38), each branch op x forward/backward x taken/not taken (24), RAW distance
1/2/3/4-7/8+ x producer class (20), adjacent instruction-class pairs (49), M-extension operand edge
classes (96), divide by zero / overflow (6), x0 destinations and rd==rs (7). It cannot see
microarchitectural events (did the predictor mispredict); those are covered by the code coverage
and the SVA covers.
RTL code coverage (Verilator `--coverage-line --coverage-toggle`, 960 programs merged in batches
of 48 because each run writes 6 MB): **line 276/290 = 95.2%**, toggle 77.4%, of RTL only. The 14
uncovered line points are explained, none is unexplained:
- 10 in `decode.sv`: load/store and illegal-opcode paths (the generator avoids them: no LSU yet);
- 3 `if (rollback)` branches in the RAT, free list and fetch: exception rollback cannot happen yet;
- 1 pipeline-stage loop in the multiplier that is empty for the configured depth.
`make cov-report` also lists the `cover property` hit counts.

### 8.8 Result on the real core
3000 random programs, 2,370,500 retired instructions, 0 mismatches, 0 hangs, 0 assertion failures,
0 bad programs, 240/240 functional bins. **No bug in ChrisPU was found.** What was found and
fixed: three generator bugs (8.2), one runner bug (8.4), one wrong property (7.4). This
is not a claim that ChrisPU has none.

---------------------------------------------------------------------------------------------

## 9. File map (verif/)

| File | Role |
|---|---|
| `Makefile` | entry points: `tools-check`, `rvfi-build/test`, `cosim-build`, `tests`, `cosim`, `regress`, `cov-build`, `cov-regress`, `cov-report`, `sva-check` |
| `rtl.f` | RTL compile order |
| `rvfi/rvfi_tap.sv` | RVFI side table and outputs (Stage 1) |
| `sva/chrispu_sva.sv` | 41 assertions, 25 covers, all `bind`-attached (Stage 3) |
| `sva/check_sva.py` | clean / triggered / fires-when-forced check for every assertion (7.7) |
| `tests/directed/*.S` | hand-written directed tests: halt_loop, fence_mix, div_stress (section 16) |
| `cosim/tb_main.cpp` | Verilator harness: memory model, reset, RVFI sampling, SVA stop, 50-cycle drain, stuck detection, late-commit count, coverage dump |
| `cosim/check_rvfi.py`, `run_rvfi.py` | RVFI self-consistency checks on riscv-tests |
| `cosim/build_tests.py`, `cosim.py` | build tests at 0x80000000; ChrisPU vs Spike comparison |
| `gen/gen_prog.py` | constrained-random program generator |
| `gen/regress.py` | parallel random regression |
| `gen/fcov.py` | functional coverage from retire logs |
| `gen/covreport.py` | merges/reads Verilator coverage, cover-property hits, uncovered lines |
| `gen/shrink.py` | ddmin shrinker |
| `README.md`, `FLOW.md` | documentation |

## 10. Reproduce from scratch
Install and build the tools (Stage 0):
```
brew install yosys sby yices2 z3 dtc boost
cd verif/third_party
git clone --depth 1 https://github.com/riscv-software-src/riscv-isa-sim.git
git clone --depth 1 https://github.com/YosysHQ/riscv-formal.git
git clone --depth 1 https://github.com/chipsalliance/riscv-dv.git
cd riscv-isa-sim && git submodule update --init --depth 1 && mkdir -p build && cd build
../configure --prefix=$PWD/../../../build/spike --with-boost=$(brew --prefix boost) \
             CFLAGS="-O2 -Wno-error" CXXFLAGS="-O2 -Wno-error"
make -j8 && make install
```
(Homebrew's `spike` is the LEGO app: do not install it.) Test sources default to
`verif/sw` (override with `SW_DIR`). Then, from the repository root:
```
make -C verif tools-check
make -C verif rvfi-test                 # Stage 1: riscv-tests through RVFI self-checks
make -C verif cosim                     # Stage 2: riscv-tests vs Spike (SVA active)
make -C verif regress SEEDS=3000        # Stage 4: random programs vs Spike (SVA active)
make -C verif cov-build && make -C verif cov-regress SEEDS=960 && make -C verif cov-report
python3 verif/gen/shrink.py --seed N --profile P --sim <failing simulator>
```
A failing seed is kept in `verif/build/regress/seed_<n>/` (prog.S, elf, both logs, report.txt).
Reproduce a seed by hand: `gen_prog.py --seed N --profile P --len 300`.

## 11. What the results prove and do not prove

Proven (on this ISA subset, this core, these stimulus generators):
- 3000 random programs and the 38 runnable riscv-tests match Spike exactly, with ~40 internal
  invariants checked every cycle and a state-equality check at every program end.
- The flow detects 11 of 12 deliberately planted, realistic out-of-order bugs; the one it does not
  is analysed as probably equivalent.
- Default RTL is unchanged (Section 6.1).

Not proven:
- Anything about loads and stores (no LSU).
- Exceptions and rollback (cannot occur yet): the RAT/free-list/fetch rollback paths and their
  assertions are untested by construction.
- That ChrisPU has no bugs. The random programs have only forward branches and bounded loops, a
  fixed one-cycle instruction memory, and no timing variation. Formal verification (Stage 5) and
  memory-latency variation (Stage 7) address that.
- Stock Yosys cannot read the SVA, so the assertions are simulation-only.
- Any claim of "N bugs found": the count for the real core is zero. State that plainly.
- The flow's effectiveness on bug types nobody thought of.

## 12. Comparison with the existing cocotb flow

Not a replacement; additive. The cocotb flow compares rd and the low 11 bits against a Python
model you wrote, runs endless generated streams, and has directed halt/DIV-kill/FENCE/JAL tests and
IPC statistics. The new flow compares PC, instruction, rd and the full 32 bits against an
independent reference, runs in a compiled C++ harness (3000 programs take about 35 s here; the
cocotb flow's speed was not measured, but it executes Python every clock), checks internal
invariants every cycle, measures coverage, shrinks failures. The cocotb flow's directed corner tests and statistics remain useful. The
random generator's ideas (dependency chains, mixes) were carried over.

## 13. What you should be able to explain

1. Why only commit is architecturally visible in an OoO core, and what RVFI is.
2. Why the side-table tap instead of widening the ROB; where each field is captured.
3. Why the same ELF runs on both sides.
4. The difference between a result-level check (Spike) and a state-level check (assertions), with
   `fl_snapshot_leak` as the example (10/300 vs 290/300).
5. What a vacuous assertion is and how the covers expose it.
7. The four mistakes in this flow and what each taught: PASS meaning too little (6.6); a property
   true only for clean halts (7.4); a runner that hid hangs (8.4); a generator that could not reach
   divider states (8.3).
8. Constrained-random vs directed; why statements are self-contained (shrinking); how termination
   is guaranteed.
9. What the tools could not do (Verilator SVA subset, Yosys cannot read SVA).

## 14. What comes next
- Stage 6: LSU (your work), then extend RVFI mem fields, the generator (load/store aliasing) and
  the assertions (store only after commit, request stable until accepted).
- Stage 7: UVM environment around the memory interface.

## 15. Stage 5 (riscv-formal): attempted and dropped
What was done: sv2v converted the core to plain Verilog (Yosys cannot read the SV packages and structs),
a riscv-formal wrapper and `checks.cfg` were written (NRET=2, XLEN=32, rv32im), 68 checks were generated,
and a reduced-size core (ROB, issue queue and decode queue of 4, small predictor) was added behind a
define. The reduced core still passed all directed tests and 300 random programs against Spike.

What happened: no check ever finished. `insn_addi_ch0` at depth 14 ran 15 minutes with Yices and gave
no answer, depth 11 was still running after 5 minutes, and the abc bmc3 engine stopped on undefined bits
(some from sv2v's flattening of the RAT array, the rest not found). So nothing was proved or disproved.

Why dropped: whole-core formal against the ISA is practical for small in-order cores, not for a 2-wide
out-of-order core with arbitrary instruction input every cycle. The flow's main evidence is Spike
co-simulation, random programs, assertions and coverage.
Removed: `verif/formal/`, the riscv-formal clone, and the reduced-size defines in `constants.sv`
(`rtl/` is back to its committed state). If formal is revisited, the realistic target is a block
(free list, branch tag allocator, RAT) with plain `assert`s, not the whole core.

## 16. Ported from the cocotb testbench
The old testbench (`git/ChrisPU/tb`: cocotb, a Python golden model, random streams) is frozen. Its
unique checks now live in this flow, so it can be retired:

| Old check | Now |
|---|---|
| "CPU STUCK, no commits for 1000 cycles" | harness `status=stuck`; `cosim.py`/`regress.py` fail it (a deadlock on a load/store is the known no-LSU limit and is skipped) |
| `test_cpu_halt`: exactly 17 commits, nothing after `done_flag`, no illegal flag | `directed-halt_loop` (count checked against Spike) + `late_commits` in the harness (must be 0) + illegal status fails the comparison |
| `test_cpu_div_stress` (infinite LCG loop) | `directed-div_stress`, a finite version (60 iterations), compared with Spike |
| `test_cpu_fence` (5% FENCEs in random code) | `fence` generator profile + `directed-fence_mix` |
| `test_cpu_jal`, `muldiv`, `ext_ops`, `dep_chain`, `random` | the `jumpy`, `muldiv`, `mixed`, `dep_chain`, `branchy` profiles |
| branches executed / taken, IPC | `make regress` prints both per profile |

Two differences to know. The old checks compared rd and only the low 11 bits of the result and never the
PC; the new ones compare all 32 bits and every PC. And the old flow was not re-run on the edited RTL: with
the verification defines off the RTL is identical to the original, so it should still pass, but that was
reasoned, not run.
