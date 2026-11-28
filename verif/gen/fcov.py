#!/usr/bin/env python3
"""Functional coverage computed from ChrisPU's RVFI retire logs (ISA level).

What it can see: the retired instruction stream (pc, insn, operand values, result, next pc).
What it cannot see: microarchitectural events (did the predictor mispredict, which issue queue
slot, was the divider busy). Those need internal signals and are covered by Verilator code coverage
and, in Stage 3, by SVA cover points.

Bins (the universe is enumerated, so holes can be listed):
  op.<name>              every implemented instruction retired at least once
  br.<op>.<dir>.<out>    each branch op x forward/backward x taken/not taken
  raw.<prod>.<dist>      a consumer reads a register written <dist> retires earlier
                         (prod = alu|mul|div|jump, dist = 1,2,3,4-7,8+)
  pair.<a>.<b>           adjacent retired instruction classes (7 x 7)
  mdiv.<op>.rs1.<c>      M-extension op seen with rs1 / rs2 of each edge class
  mdiv.<op>.rs2.<c>        (zero, one, minus1, intmin, intmax, other)
  div.by_zero.<op>, div.overflow.<op>     the two special divide cases
  rd.x0.<class>          an instruction whose destination is x0 (result discarded)
  rd.eq_rs1 / rd.eq_rs2  destination equals a source (WAR/WAW within one instruction)
"""
M32 = 0xFFFFFFFF

R_NAMES = {(0, 0): "add", (0x20, 0): "sub", (0, 1): "sll", (0, 2): "slt", (0, 3): "sltu",
           (0, 4): "xor", (0, 5): "srl", (0x20, 5): "sra", (0, 6): "or", (0, 7): "and"}
I_NAMES = {0: "addi", 2: "slti", 3: "sltiu", 4: "xori", 6: "ori", 7: "andi"}
M_NAMES = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
BR_NAMES = {0: "beq", 1: "bne", 4: "blt", 5: "bge", 6: "bltu", 7: "bgeu"}
CLASSES = ["alu", "mul", "div", "branch", "jal", "jalr", "load", "store", "other"]
LD_NAMES = {0: "lb", 1: "lh", 2: "lw", 4: "lbu", 5: "lhu"}
ST_NAMES = {0: "sb", 1: "sh", 2: "sw"}
STLD_RELS = ["exact", "inside", "covers"]   # aligned accesses either nest or are disjoint
STLD_DISTS = ["1", "2", "3-4", "5-8"]
DISTS = ["1", "2", "3", "4-7", "8+"]
EDGE_CLASSES = ["zero", "one", "minus1", "intmin", "intmax", "other"]


def decode(insn):
    """Returns (name, class) for an implemented RV32IM instruction, else (None, None)."""
    op = insn & 0x7F
    f3 = (insn >> 12) & 7
    f7 = (insn >> 25) & 0x7F
    if op == 0x33:
        if f7 == 1:
            n = M_NAMES[f3]
            return n, ("div" if f3 >= 4 else "mul")
        n = R_NAMES.get((f7, f3))
        return (n, "alu") if n else (None, None)
    if op == 0x13:
        if f3 == 1:
            return "slli", "alu"
        if f3 == 5:
            return ("srai" if f7 == 0x20 else "srli"), "alu"
        return I_NAMES.get(f3), "alu"
    if op == 0x37:
        return "lui", "alu"
    if op == 0x17:
        return "auipc", "alu"
    if op == 0x63:
        return BR_NAMES.get(f3), "branch"
    if op == 0x6F:
        return "jal", "jal"
    if op == 0x67:
        return "jalr", "jalr"
    if op == 0x03:
        n = LD_NAMES.get(f3)
        return (n, "load") if n else (None, None)
    if op == 0x23:
        n = ST_NAMES.get(f3)
        return (n, "store") if n else (None, None)
    if op == 0x0F:
        return "fence", "other"
    return None, None


def edge_class(v):
    v &= M32
    return {0: "zero", 1: "one", M32: "minus1", 0x80000000: "intmin", 0x7FFFFFFF: "intmax"}.get(v, "other")


def universe():
    u = set()
    ops = (list(R_NAMES.values()) + list(I_NAMES.values()) + ["slli", "srli", "srai", "lui", "auipc",
           "jal", "jalr", "fence"] + M_NAMES + list(BR_NAMES.values())
           + list(LD_NAMES.values()) + list(ST_NAMES.values()))
    u |= {f"op.{o}" for o in ops}
    for b in BR_NAMES.values():
        for d in ("fwd", "bwd"):
            for o in ("taken", "not"):
                u.add(f"br.{b}.{d}.{o}")
    for p in ("alu", "mul", "div", "jump", "load"):
        for d in DISTS:
            u.add(f"raw.{p}.{d}")
    for a in CLASSES:
        for b in CLASSES:
            u.add(f"pair.{a}.{b}")
    for m in M_NAMES:
        for c in EDGE_CLASSES:
            u.add(f"mdiv.{m}.rs1.{c}")
            u.add(f"mdiv.{m}.rs2.{c}")
    for m in M_NAMES[4:]:
        u.add(f"div.by_zero.{m}")
        u.add(f"div.overflow.{m}" if m in ("div", "rem") else f"div.by_zero.{m}")
    for c in ("alu", "mul", "div", "jal", "jalr", "load"):
        u.add(f"rd.x0.{c}")
    for rel in STLD_RELS:
        for d in STLD_DISTS:
            u.add(f"mem.stld.{rel}.{d}")
    u |= {"mem.ld_no_store", "mem.x0_store"}
    for k, n in (("b", 4), ("h", 2)):
        for kind in ("ld", "st"):
            for o in range(0, 4, 4 // n):
                u.add(f"mem.off.{kind}{k}.{o}")
    u |= {"rd.eq_rs1", "rd.eq_rs2"}
    return u


def stld_dist(d):
    return "1" if d == 1 else "2" if d == 2 else "3-4" if d <= 4 else "5-8"


def lanes(r, mask):
    base = r["maddr"] & ~3
    return {base + k for k in range(4) if (mask >> k) & 1}


def dist_bin(d):
    return "1" if d == 1 else "2" if d == 2 else "3" if d == 3 else "4-7" if d < 8 else "8+"


def cover(rows):
    """rows: dicts with pc, insn, rs1, rs1v, rs2, rs2v, rd, rdv, npc (see cosim.parse_dut)."""
    hit = set()
    last_writer = {}      # arch reg -> (retire index, producer class)
    prev_cls = None
    stores = []           # (retire index, set of byte addresses, address, mask) of recent stores
    for i, r in enumerate(rows):
        name, cls = decode(r["insn"])
        if name is None:
            continue
        hit.add(f"op.{name}")
        if prev_cls is not None:
            hit.add(f"pair.{prev_cls}.{cls}")
        prev_cls = cls

        if cls == "branch":
            direction = "bwd" if r["npc"] < r["pc"] else "fwd"
            taken = r["npc"] != r["pc"] + 4
            # a taken branch with offset > 0 is fwd, a not-taken one: direction from the encoding
            imm_neg = (r["insn"] >> 31) & 1
            direction = "bwd" if imm_neg else "fwd"
            hit.add(f"br.{name}.{direction}.{'taken' if taken else 'not'}")

        uses = []
        op = r["insn"] & 0x7F
        if op in (0x33, 0x63):
            uses = [r["rs1"], r["rs2"]]
        elif op in (0x13, 0x67, 0x03):
            uses = [r["rs1"]]
        elif op == 0x23:
            uses = [r["rs1"], r["rs2"]]
        for u in uses:
            if u and u in last_writer:
                j, pc_ = last_writer[u]
                hit.add(f"raw.{pc_}.{dist_bin(i - j)}")

        if cls in ("load", "store") and "maddr" in r:
            if name[1] in "bh":
                hit.add(f"mem.off.{'ld' if cls == 'load' else 'st'}{name[1]}.{r['maddr'] & 3}")
            if cls == "store":
                stores.append((i, lanes(r, r["wmask"]), r["maddr"], r["wmask"]))
                del stores[:-16]
                if r["rs2"] == 0:
                    hit.add("mem.x0_store")
            else:
                mine = lanes(r, r["rmask"])
                near = [s for s in stores if i - s[0] <= 8 and s[1] & mine]
                if not near:
                    hit.add("mem.ld_no_store")
                else:
                    j, sb, saddr, smask = near[-1]
                    rel = ("exact" if sb == mine else "inside" if mine < sb else "covers" if sb < mine else "partial")
                    hit.add(f"mem.stld.{rel}.{stld_dist(i - j)}")

        if cls in ("mul", "div"):
            hit.add(f"mdiv.{name}.rs1.{edge_class(r['rs1v'])}")
            hit.add(f"mdiv.{name}.rs2.{edge_class(r['rs2v'])}")
            if cls == "div":
                if r["rs2v"] == 0:
                    hit.add(f"div.by_zero.{name}")
                if name in ("div", "rem") and r["rs1v"] == 0x80000000 and r["rs2v"] == M32:
                    hit.add(f"div.overflow.{name}")

        # destination of the instruction as written in the encoding (rd field), not rvfi rd (x0 -> 0)
        enc_rd = (r["insn"] >> 7) & 31 if op not in (0x63, 0x23, 0x0F) else None
        if enc_rd == 0 and cls in ("alu", "mul", "div", "jal", "jalr", "load"):
            hit.add(f"rd.x0.{cls}")
        if enc_rd:
            if op in (0x33, 0x13, 0x67, 0x63) and enc_rd == r["rs1"] and r["rs1"]:
                hit.add("rd.eq_rs1")
            if op == 0x33 and enc_rd == r["rs2"] and r["rs2"]:
                hit.add("rd.eq_rs2")
            last_writer[enc_rd] = (i, "jump" if cls in ("jal", "jalr") else cls if cls in ("alu", "mul", "div", "load") else "alu")
    return hit


def report(hit, title="functional coverage"):
    u = universe()
    h = hit & u
    groups = {}
    for b in sorted(u):
        g = b.split(".")[0]
        groups.setdefault(g, [0, 0, []])
        groups[g][1] += 1
        if b in h:
            groups[g][0] += 1
        else:
            groups[g][2].append(b)
    lines = [f"{title}: {len(h)}/{len(u)} bins ({100.0 * len(h) / len(u):.1f}%)"]
    for g, (a, t, holes) in groups.items():
        lines.append(f"  {g:6s} {a:4d}/{t:<4d} {100.0 * a / t:5.1f}%")
    return "\n".join(lines), {g: v[2] for g, v in groups.items()}
