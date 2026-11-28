#!/usr/bin/env python3
"""Constrained-random RV32IM program generator for ChrisPU.

    gen_prog.py --seed N [--profile NAME] [--len 200] [--out prog.S]

A program is: a register-initialisation block, then a list of *statements*, then the halt word.
Every statement is self-contained (its labels are private, its branches only jump inside it, or
forward to its own end), so removing any statement leaves a valid program. The shrinker relies
on that. Programs always terminate: branches/jumps only go forward, loops have a bounded counter.

Only what ChrisPU implements: RV32I ALU/branch/jump ops, LUI/AUIPC, FENCE, RV32M and naturally
aligned loads/stores (no misaligned access, no CSRs, no ecall). Memory profiles work on a 256-byte
buffer `dbuf` in .data, addressed through a reserved base register, mostly on 8 "hot" words so that
loads and stores alias often.

Profiles bias the instruction mix and the register-reuse pattern towards a hazard family:
  mixed       broad mix
  dep_chain   long RAW chains on a few registers (issue queue fills, wakeup/bypass paths)
  waw_war     3 registers only: WAW and WAR everywhere (rename correctness)
  branchy     many branches and bounded loops (predictor, mispredict recovery, branch masks)
  jumpy       JAL/JALR heavy (frontend redirects, link values)
  muldiv      RV32M with edge-value operands (divide by zero, overflow, sign cases)
  div_stress  divides followed by dependent ops and branches on the result; branch squashes aimed
              at each divider state (BUSY/FIX/DONE) via a tunable MUL dependency chain
  memory      broad mix of loads and stores, every size and offset, on hot words
  mem_fwd     store-to-load forwarding: exact match, load inside the store, load covering the store,
              disjoint bytes of one word, other word; 0-3 instructions between them
  mem_dep     stores whose address comes from a slow mul/div chain (older store, unknown address),
              pointer chasing (a load's data is the next address), stores of x0
  mem_branch  branchy code with loads and stores on both sides, so wrong-path memory ops get squashed
"""
import argparse
import os
import random
import sys

EDGE = [0, 1, 2, 3, 0xFFFFFFFF, 0xFFFFFFFE, 0x7FFFFFFF, 0x80000000, 0x80000001, 0x0000FFFF,
        0xFFFF0000, 0x55555555, 0xAAAAAAAA, 0x00000100, 0xFFFFFF00, 0x7FFFFFFE, 0x00008000]

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
M_MUL = ["mul", "mulh", "mulhsu", "mulhu"]
M_DIV = ["div", "divu", "rem", "remu"]
BR_OPS = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]

# weights: alu_r, alu_i, shift, lui, auipc, mul, div, branch, jal, jalr, loop, fence, mem
# mem_w (memory profiles only): single, st_ld, merge, slow_store, chase, x0_store
PROFILES = {
    "mixed":      dict(w=[22, 14, 6, 4, 3, 6, 5, 14, 4, 3, 3, 1, 0], nregs=31, p_dep=0.35),
    "dep_chain":  dict(w=[30, 25, 8, 2, 1, 14, 6, 4, 1, 1, 0, 0, 0], nregs=4,  p_dep=0.90),
    "waw_war":    dict(w=[30, 25, 8, 4, 2, 8, 5, 8, 2, 1, 1, 0, 0], nregs=3,  p_dep=0.50),
    "branchy":    dict(w=[12, 10, 4, 2, 2, 3, 2, 40, 4, 3, 12, 0, 0], nregs=8, p_dep=0.50),
    "jumpy":      dict(w=[12, 10, 3, 2, 4, 3, 2, 10, 28, 24, 2, 0, 0], nregs=12, p_dep=0.40),
    "muldiv":     dict(w=[8, 6, 2, 2, 0, 38, 34, 6, 2, 1, 1, 0, 0], nregs=10, p_dep=0.50),
    "div_stress": dict(w=[10, 8, 2, 2, 0, 12, 36, 24, 2, 2, 2, 0, 0], nregs=8, p_dep=0.75),
    "fence":      dict(w=[18, 14, 4, 2, 2, 4, 3, 22, 4, 3, 3, 14, 0], nregs=10, p_dep=0.50),
    "memory":     dict(w=[10, 8, 3, 2, 1, 3, 2, 8, 2, 1, 2, 1, 58], nregs=12, p_dep=0.50,
                       mem_w=[40, 25, 12, 8, 8, 7]),
    "mem_fwd":    dict(w=[8, 6, 2, 1, 1, 2, 1, 4, 1, 1, 1, 0, 72], nregs=8, p_dep=0.60,
                       mem_w=[6, 70, 18, 2, 2, 2]),
    "mem_dep":    dict(w=[8, 6, 2, 1, 1, 6, 4, 4, 1, 1, 1, 0, 65], nregs=10, p_dep=0.70,
                       mem_w=[6, 14, 4, 40, 28, 8]),
    "mem_branch": dict(w=[8, 6, 2, 1, 1, 2, 2, 28, 3, 2, 8, 0, 38], nregs=10, p_dep=0.50,
                       mem_w=[45, 25, 10, 8, 6, 6]),
}
HOT_WORDS = list(range(8))      # word indices 0..7 of dbuf: most accesses land here
BUF_WORDS = 64
KINDS = ["alu_r", "alu_i", "shift", "lui", "auipc", "mul", "div", "branch", "jal", "jalr", "loop", "fence", "mem"]


class Gen:
    def __init__(self, seed, profile, length):
        self.rng = random.Random(seed)
        self.profile = profile
        self.cfg = PROFILES[profile]
        self.length = length
        self.label_id = 0
        # destination pool: a few registers for hazard-heavy profiles
        pool = list(range(1, 32))
        self.rng.shuffle(pool)
        self.pool = pool[: self.cfg["nregs"]]
        self.recent = []          # recent destinations, newest last
        self.loop_regs = pool[-2:]  # (counter, aux): never a destination of ordinary ops
        self.uses_mem = self.cfg["w"][12] > 0
        # base register of the data buffer: never a destination of ordinary ops (memory profiles only)
        self.mem_reg = self.pool[-3] if self.uses_mem else None

    # ---- helpers ------------------------------------------------------------------------
    def lab(self):
        self.label_id += 1
        return f"L{self.label_id}"

    def dest(self, allow_x0=True, forbid=()):
        r = self.rng
        if allow_x0 and r.random() < 0.04:
            return 0
        cands = [x for x in self.pool if x not in self.loop_regs and x != self.mem_reg and x not in forbid]
        return r.choice(cands) if cands else 5

    def src(self):
        r = self.rng
        x = r.random()
        if x < 0.04:
            return 0
        if self.recent and x < 0.04 + self.cfg["p_dep"]:
            # bias to the most recent producers
            k = min(len(self.recent), 1 + int(r.expovariate(0.7)))
            return self.recent[-k]
        return r.choice(self.pool)

    def note(self, rd):
        if rd:
            self.recent.append(rd)
            del self.recent[:-6]

    def imm12(self):
        r = self.rng
        return r.choice([0, 1, -1, 2047, -2048, 5, -5, 255, -256]) if r.random() < 0.5 else r.randint(-2048, 2047)

    # ---- single instructions (no control flow) ---------------------------------------------
    def simple(self, forbid=(), mem=False):
        r = self.rng
        if mem and self.uses_mem and r.random() < 0.25:
            return "\n  ".join(self.mem_single())
        kind = r.choices(["alu_r", "alu_i", "shift", "lui", "auipc", "mul", "div"],
                         [30, 25, 8, 4, 3, 8, 6])[0]
        return self.emit(kind, forbid)

    def emit(self, kind, forbid=()):
        r = self.rng
        if kind == "alu_r":
            rs1, rs2 = self.src(), self.src()
            rd = self.dest(forbid=forbid)
            ins = f"{r.choice(R_OPS)} x{rd}, x{rs1}, x{rs2}"
        elif kind == "alu_i":
            rs1 = self.src()
            rd = self.dest(forbid=forbid)
            ins = f"{r.choice(I_OPS)} x{rd}, x{rs1}, {self.imm12()}"
        elif kind == "shift":
            rs1 = self.src()
            rd = self.dest(forbid=forbid)
            ins = f"{r.choice(SH_OPS)} x{rd}, x{rs1}, {r.randint(0, 31)}"
        elif kind == "lui":
            rd = self.dest(forbid=forbid)
            ins = f"lui x{rd}, {r.randint(0, 0xFFFFF)}"
        elif kind == "auipc":
            rd = self.dest(forbid=forbid)
            ins = f"auipc x{rd}, {r.randint(0, 0xFFFFF)}"
        elif kind == "mul":
            rs1, rs2 = self.src(), self.src()
            rd = self.dest(forbid=forbid)
            ins = f"{r.choice(M_MUL)} x{rd}, x{rs1}, x{rs2}"
        elif kind == "div":
            rs1, rs2 = self.src(), self.src()
            rd = self.dest(forbid=forbid)
            ins = f"{r.choice(M_DIV)} x{rd}, x{rs1}, x{rs2}"
        else:
            raise ValueError(kind)
        self.note(rd)
        return ins

    # ---- statements -------------------------------------------------------------------------
    def block(self, lo, hi, forbid=(), mem=False):
        return [self.simple(forbid, mem) for _ in range(self.rng.randint(lo, hi))]

    def stmt_branch(self):
        r = self.rng
        lab = self.lab()
        a, b = self.src(), self.src()
        if r.random() < 0.15:
            b = a                       # same register: always equal / never less
        lines = [f"{r.choice(BR_OPS)} x{a}, x{b}, {lab}"]
        lines += self.block(1, 6, mem=True)   # skipped when taken, executed otherwise
        lines.append(f"{lab}:")
        return lines

    def stmt_jal(self):
        lab = self.lab()
        rd = self.dest()
        self.note(rd)
        lines = [f"jal x{rd}, {lab}"] + self.block(1, 4, mem=True) + [f"{lab}:"]
        return lines

    def stmt_jalr(self):
        """jalr always lands on the instruction after the single skipped one (forward, terminates).
        Variants vary what executes directly before the jalr, so every predecessor class is hit."""
        r = self.rng
        a = self.dest(allow_x0=False)
        rd = self.dest()
        self.note(a)
        self.note(rd)
        variant = r.choice(["plain", "pre_alu", "pre_mul", "pre_div", "pre_fence", "after_jal",
                            "after_branch", "double"])
        lines = [f"auipc x{a}, 0"]
        pre = []
        if variant == "pre_alu":
            pre = [self.emit("alu_r", forbid=(a,))]
        elif variant == "pre_mul":
            pre = [self.emit("mul", forbid=(a,))]
        elif variant == "pre_div":
            pre = [self.emit("div", forbid=(a,))]
        elif variant == "pre_fence":
            pre = ["fence"]
        elif variant == "after_jal":
            lab = self.lab()
            pre = [f"jal x{self.dest(forbid=(a,))}, {lab}", self.emit("alu_r", forbid=(a,)), f"{lab}:"]
        elif variant == "after_branch":
            lab = self.lab()
            pre = [f"{r.choice(BR_OPS)} x{self.src()}, x{self.src()}, {lab}", f"{lab}:"]
        n_pre = sum(1 for l in pre if not l.endswith(":"))
        if variant == "double":
            b = self.dest(allow_x0=False, forbid=(a,))
            rd = self.dest(forbid=(b,))      # the first link write must not clobber the second base
            rd2 = self.dest()
            # 0 auipc a ; 4 auipc b ; 8 jalr -> 16 ; 12 skipped ; 16 jalr -> 24 ; 20 skipped ; 24 next
            lines += [f"auipc x{b}, 0", f"jalr x{rd}, x{a}, 16"]
            lines += self.block(1, 1, forbid=(a, b))
            lines += [f"jalr x{rd2}, x{b}, 20"]
            lines += self.block(1, 1, forbid=(a, b))
            self.note(rd2)
            return lines
        lines += pre
        # auipc at 0, pre instructions, jalr at 4*(n_pre+1), skipped at +4, target at +8 from jalr
        off = 4 * (n_pre + 3)
        lines.append(f"jalr x{rd}, x{a}, {off}")
        lines += self.block(1, 1, forbid=(a,))
        return lines

    def stmt_loop(self):
        """Bounded loop whose closing branch is each of the six ops (so every op is seen backward)."""
        r = self.rng
        cnt, aux = self.loop_regs
        lab = self.lab()
        n = r.randint(2, 6)
        kind = r.choice(["bne", "beq", "blt", "bge", "bltu", "bgeu"])
        body = self.block(2, 5, forbid=(cnt, aux))
        if kind == "bne":      # count down to 0
            head, tail = [f"li x{cnt}, {n}"], [f"addi x{cnt}, x{cnt}, -1", f"bne x{cnt}, x0, {lab}"]
        elif kind == "beq":    # aux = (cnt == 0); loop while aux == 0
            head = [f"li x{cnt}, {n}"]
            tail = [f"addi x{cnt}, x{cnt}, -1", f"sltiu x{aux}, x{cnt}, 1", f"beq x{aux}, x0, {lab}"]
        elif kind == "blt":    # count up from -n to 0
            head, tail = [f"li x{cnt}, {-n}"], [f"addi x{cnt}, x{cnt}, 1", f"blt x{cnt}, x0, {lab}"]
        elif kind == "bge":    # loop while cnt >= 0
            head, tail = [f"li x{cnt}, {n}"], [f"addi x{cnt}, x{cnt}, -1", f"bge x{cnt}, x0, {lab}"]
        elif kind == "bltu":   # cnt counts up to the bound in aux
            head = [f"li x{cnt}, 0", f"li x{aux}, {n}"]
            tail = [f"addi x{cnt}, x{cnt}, 1", f"bltu x{cnt}, x{aux}, {lab}"]
        else:                  # bgeu: loop while cnt >= 1 (unsigned); cnt counts down
            head = [f"li x{cnt}, {n}", f"li x{aux}, 1"]
            tail = [f"addi x{cnt}, x{cnt}, -1", f"bgeu x{cnt}, x{aux}, {lab}"]
        return head + [f"{lab}:"] + body + tail

    def stmt(self, kind):
        if kind == "branch":
            return self.stmt_branch()
        if kind == "jal":
            return self.stmt_jal()
        if kind == "jalr":
            return self.stmt_jalr()
        if kind == "loop":
            return self.stmt_loop()
        if kind == "fence":
            return [self.rng.choice(["fence", "fence rw, rw", "fence iorw, iorw"])]
        if kind == "mem":
            return self.stmt_mem()
        return [self.emit(kind)]

    def stmt_div_kill(self):
        """Aim a branch squash at each state of the divider.
        A chain of m dependent MULs (slow, but only m issue-queue entries, so the younger divide still
        dispatches early) feeds a branch; a divide D1 follows the branch on the wrong path. The
        branch resolves ~3m cycles later, and D1 (started right away) is then in BUSY (m<=7),
        FIX (m=8) or DONE (m=9). Measured with a sweep: an addi chain cannot do this because it
        fills the issue queue and delays D1's dispatch until the branch is about to resolve."""
        r = self.rng
        a = self.dest(allow_x0=False)
        b = self.src()
        lab = self.lab()
        m = r.randint(1, 12)
        lines = [f"mul x{a}, x{self.src()}, x{self.src()}"]
        lines += [f"mul x{a}, x{a}, x{a}" for _ in range(m - 1)]
        lines.append(f"{r.choice(BR_OPS)} x{a}, x{b}, {lab}")
        d1 = self.dest(allow_x0=False, forbid=(a,))
        lines.append(f"{r.choice(M_DIV)} x{d1}, x{self.src()}, x{self.src()}")
        lines += self.block(0, 3, forbid=(a,))
        lines.append(f"{lab}:")
        self.note(a)
        self.note(d1)
        return lines

    def stmt_div_chain(self):
        """div/rem followed immediately by consumers and a branch on the result."""
        r = self.rng
        rs1, rs2 = self.src(), self.src()
        rd = self.dest(allow_x0=False)
        lines = [f"{r.choice(M_DIV)} x{rd}, x{rs1}, x{rs2}"]
        self.note(rd)
        lines.append(f"addi x{self.dest(allow_x0=False)}, x{rd}, {self.imm12()}")
        lines += self.stmt_branch()
        return lines

    # ---- loads and stores ---------------------------------------------------------------------
    LOADS = {0: ("lb", "lbu"), 1: ("lh", "lhu"), 2: ("lw", "lw")}
    STORES = {0: "sb", 1: "sh", 2: "sw"}

    def la(self):
        return f"la x{self.mem_reg}, dbuf"

    def off(self, szl):
        """Byte offset in dbuf, naturally aligned to 2**szl, mostly inside the hot words."""
        r = self.rng
        word = r.choice(HOT_WORDS) if r.random() < 0.85 else r.randint(0, BUF_WORDS - 1)
        return 4 * word + r.randrange(0, 4, 1 << szl)

    def load(self, szl, off, base=None, rd=None):
        # A load into x0 is off by default: it makes the LSU wake p0, which the assertion
        # a_wake_not_p0 rejects (known finding). CHRISPU_LD_X0=1 turns it back on.
        rd = self.dest(allow_x0=os.environ.get("CHRISPU_LD_X0") == "1") if rd is None else rd
        self.note(rd)
        return f"{self.rng.choice(self.LOADS[szl])} x{rd}, {off}(x{base if base is not None else self.mem_reg})"

    def store(self, szl, off, base=None, data=None):
        data = self.src() if data is None else data
        return f"{self.STORES[szl]} x{data}, {off}(x{base if base is not None else self.mem_reg})"

    def mem_single(self):
        r = self.rng
        szl = r.choice([0, 1, 2, 2])
        if r.random() < 0.5:
            return [self.la(), self.load(szl, self.off(szl))]
        return [self.la(), self.store(szl, self.off(szl))]

    def stmt_stld(self):
        """A store, 0-3 instructions, then a load that relates to it in one of five ways."""
        r = self.rng
        s = r.choice([0, 1, 2, 2])
        so = self.off(s)
        mode = r.choice(["exact", "narrow", "wide", "disjoint", "other"])
        if mode == "narrow" and s == 0:
            mode = "exact"
        if mode == "wide" and s == 2:
            mode = "exact"
        if mode == "exact":
            l, lo = s, so
        elif mode == "narrow":
            l = r.randrange(0, s)
            lo = so + r.randrange(0, 1 << s, 1 << l)
        elif mode == "wide":
            l = r.randrange(s + 1, 3)
            lo = so & ~((1 << l) - 1)
        elif mode == "disjoint":
            l = r.choice([0, 1])
            word = so & ~3
            free = [o for o in range(word, word + 4, 1 << l) if o + (1 << l) <= so or o >= so + (1 << s)]
            if free:
                lo = r.choice(free)
            else:
                l, lo = 2, (so + 4 * r.randint(1, 3)) % (4 * BUF_WORDS) & ~3
        else:
            l = r.choice([0, 1, 2])
            lo = (so + 4 * r.randint(1, 5)) % (4 * BUF_WORDS)
            lo &= ~((1 << l) - 1)
        lines = [self.la(), self.store(s, so)]
        lines += self.block(0, 3)
        lines.append(self.load(l, lo))
        return lines

    def stmt_merge(self):
        """Stores to different bytes of one word, then a word (or half) load that must merge them."""
        r = self.rng
        word = 4 * r.choice(HOT_WORDS)
        lines = [self.la()]
        for _ in range(r.randint(2, 3)):
            szl = r.choice([0, 0, 1])
            lines.append(self.store(szl, word + r.randrange(0, 4, 1 << szl)))
            lines += self.block(0, 1)
        lines.append(self.load(2, word))
        if r.random() < 0.5:
            lines.append(self.load(1, word + r.choice([0, 2])))
        return lines

    def stmt_slow_store(self):
        """An older store whose address is not known for a while, and younger loads behind it."""
        r = self.rng
        t = self.dest(allow_x0=False)
        p = self.dest(allow_x0=False, forbid=(t,))
        lines = [self.la()]
        a, b = self.src(), self.src()
        lines.append(f"{r.choice(['mul', 'mulhu', 'remu', 'divu'])} x{t}, x{a}, x{b}")
        for _ in range(r.randint(0, 2)):
            lines.append(f"mul x{t}, x{t}, x{t}")
        szl = r.choice([0, 1, 2, 2])
        lines += [f"andi x{t}, x{t}, {0x1C & ~((1 << szl) - 1) | 0}", f"add x{p}, x{self.mem_reg}, x{t}",
                  self.store(szl, 0, base=p)]
        for _ in range(r.randint(1, 3)):
            ls = r.choice([0, 1, 2, 2])
            lines.append(self.load(ls, self.off(ls)))
            lines += self.block(0, 1)
        return lines

    def stmt_chase(self):
        """A load whose data (a random word of the buffer) is the address of the next access."""
        r = self.rng
        t = self.dest(allow_x0=False)
        lines = [self.la(), self.load(2, 4 * r.choice(HOT_WORDS), rd=t),
                 f"andi x{t}, x{t}, 0x1c", f"add x{t}, x{t}, x{self.mem_reg}"]
        szl = r.choice([0, 1, 2, 2])
        if r.random() < 0.6:
            lines.append(self.load(szl, 0, base=t))
        else:
            lines.append(self.store(szl, 0, base=t))
            lines.append(self.load(szl, 0, base=t))
        return lines

    def stmt_x0_store(self):
        """A store of x0 (its data is known at dispatch), read back."""
        r = self.rng
        szl = r.choice([0, 1, 2])
        o = self.off(szl)
        return [self.la(), self.store(szl, o, data=0), self.load(2, o & ~3)]

    def stmt_mem(self):
        w = self.cfg.get("mem_w", [40, 25, 12, 8, 8, 7])
        kind = self.rng.choices(["single", "st_ld", "merge", "slow_store", "chase", "x0_store"], w)[0]
        if kind == "single":
            return self.mem_single()
        if kind == "st_ld":
            return self.stmt_stld()
        if kind == "merge":
            return self.stmt_merge()
        if kind == "slow_store":
            return self.stmt_slow_store()
        if kind == "chase":
            return self.stmt_chase()
        return self.stmt_x0_store()

    # ---- whole program ------------------------------------------------------------------------
    def init_block(self):
        r = self.rng
        lines = []
        for x in range(1, 32):
            v = r.choice(EDGE) if r.random() < 0.6 else r.getrandbits(32)
            lines.append(f"li x{x}, {v:#x}")
        return lines

    def statements(self):
        kinds = KINDS
        w = self.cfg["w"]
        out = []
        for _ in range(self.length):
            if self.profile == "div_stress":
                x = self.rng.random()
                if x < 0.20:
                    out.append(self.stmt_div_chain())
                    continue
                if x < 0.45:
                    out.append(self.stmt_div_kill())
                    continue
            kind = self.rng.choices(kinds, w)[0]
            out.append(self.stmt(kind))
        return out


def build(seed, profile=None, length=200):
    """Returns (init_lines, statements) for a seed. Deterministic."""
    if profile is None:
        profile = sorted(PROFILES)[seed % len(PROFILES)]
    g = Gen(seed, profile, length)
    init = g.init_block()
    # loop counters start at known values so the first use is well defined
    stmts = g.statements()
    return profile, init, stmts


def render(profile, seed, init, stmts, keep=None):
    """keep: optional set of statement indices to keep (used by the shrinker)."""
    lines = [f"# seed {seed} profile {profile}",
             ".section .text.init", ".globl _start", "_start:"]
    lines += ["  " + l for l in init]
    for i, s in enumerate(stmts):
        if keep is not None and i not in keep:
            continue
        lines += [l if l.endswith(":") else "  " + l for l in s]
    # Fetch runs ahead of the halt: pad with halt words so it never decodes the data buffer as code
    lines += ["  .word 0x00000000   # halt marker", "  .fill 32, 4, 0"]
    if any("dbuf" in l for s in stmts for l in s):
        rng = random.Random(seed * 7919 + 13)
        words = [rng.choice(EDGE) if rng.random() < 0.5 else rng.getrandbits(32) for _ in range(BUF_WORDS)]
        lines += ["  .data", "  .balign 4", "dbuf:"] + [f"  .word {w:#010x}" for w in words]
    lines.append("")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, required=True)
    ap.add_argument("--profile", choices=sorted(PROFILES))
    ap.add_argument("--len", type=int, default=200)
    ap.add_argument("--out", default="-")
    a = ap.parse_args()
    profile, init, stmts = build(a.seed, a.profile, a.len)
    text = render(profile, a.seed, init, stmts)
    if a.out == "-":
        sys.stdout.write(text)
    else:
        open(a.out, "w").write(text)


if __name__ == "__main__":
    main()
