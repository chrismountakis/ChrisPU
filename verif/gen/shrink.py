#!/usr/bin/env python3
"""Shrink a failing random program to a minimal one (delta debugging).

    shrink.py --seed N [--profile P] [--len L] [--sim PATH] [--out min.S]

Regenerates the program for the seed, then repeatedly deletes groups of statements (ddmin) and
keeps a deletion only if the program still FAILS THE SAME WAY. Statements are self-contained
(private labels, branches stay inside them), so any subset assembles and terminates.
The register-initialisation block is always kept.

"Same way" = the same failure class, so shrinking does not drift to a different bug:
  ASSERT:<name>   an SVA assertion fired
  HANG            ChrisPU did not halt but Spike did
  ILLEGAL         ChrisPU halted on an illegal instruction
  MISMATCH:<kind> first difference is pc / instruction / destination / value / length
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
VERIF = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(VERIF, "cosim"))
import cosim as cs      # noqa: E402
import gen_prog         # noqa: E402
import regress          # noqa: E402

CC = regress.CC
CFLAGS = regress.CFLAGS


def classify(src_text, a, work):
    """Assemble + run + compare one program. Returns failure class string, or None if it passes."""
    src = os.path.join(work, "p.S")
    open(src, "w").write(src_text)
    elf, binp, dlog = (os.path.join(work, n) for n in ("p.elf", "p.bin", "dut.log"))
    r = subprocess.run([CC, *CFLAGS, "-T" + a.ld, src, "-o", elf], capture_output=True, text=True)
    if r.returncode:
        return "ASM-ERROR"
    subprocess.run(["riscv64-elf-objcopy", "-O", "binary", elf, binp], check=True)
    r = subprocess.run([a.sim, binp, dlog, str(a.cycles), a.base], capture_output=True, text=True, timeout=300)
    dut, end = cs.parse_dut(dlog) if os.path.exists(dlog) else ([], {})
    if end.get("status") == "assert" or (r.returncode != 0 and not end):
        m = re.search(r"Assertion failed in (\S+?):", r.stdout + r.stderr)
        return "ASSERT:" + (m.group(1).split(".")[-1] if m else "?")
    sp = subprocess.run([a.spike, "--isa=rv32im", f"-m{a.base}:0x100000", f"--pc={a.base}",
                         f"--instructions={len(dut) + 64}", "--log-commits", elf],
                        capture_output=True, text=True, timeout=120)
    ref = cs.parse_spike(sp.stderr + sp.stdout)
    i, why = cs.compare(dut, ref)
    if i is not None:
        return "MISMATCH:" + why.split(":")[0].split()[0]
    if end.get("status") == "timeout":
        return "HANG"
    if end.get("status") == "illegal":
        return "ILLEGAL"
    if len(dut) != len(ref):
        return "MISMATCH:length"
    return None


def ddmin(items, fails):
    """Smallest subset of `items` (kept in order) for which fails(subset) is True."""
    n = 2
    while len(items) >= 2:
        chunk = max(1, len(items) // n)
        subsets = [items[i:i + chunk] for i in range(0, len(items), chunk)]
        reduced = False
        for k in range(len(subsets)):
            complement = [x for j, sub in enumerate(subsets) if j != k for x in sub]
            if complement and fails(complement):
                items, n, reduced = complement, max(n - 1, 2), True
                break
        if not reduced:
            if chunk == 1:
                break
            n = min(len(items), n * 2)
    return items


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, required=True)
    ap.add_argument("--profile", choices=sorted(gen_prog.PROFILES))
    ap.add_argument("--len", type=int, default=300)
    ap.add_argument("--base", default="0x80000000")
    ap.add_argument("--sim", default=os.path.join(VERIF, "build/obj_cosim/VChrisPU"))
    ap.add_argument("--cycles", type=int, default=150000)
    ap.add_argument("--spike", default=os.path.join(VERIF, "build/spike/bin/spike"))
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    a.ld = regress.ensure_link_script(a.base)

    profile, init, stmts = gen_prog.build(a.seed, a.profile, a.len)
    with tempfile.TemporaryDirectory() as work:
        full = gen_prog.render(profile, a.seed, init, stmts)
        want = classify(full, a, work)
        if want is None:
            sys.exit(f"seed {a.seed} ({profile}) does not fail on {a.sim}: nothing to shrink")
        print(f"seed {a.seed} [{profile}] fails as {want} with {len(stmts)} statements; shrinking...")
        calls = [0]

        def fails(idx):
            calls[0] += 1
            return classify(gen_prog.render(profile, a.seed, init, stmts, keep=set(idx)), a, work) == want

        keep = ddmin(list(range(len(stmts))), fails)
        minimal = gen_prog.render(profile, a.seed, init, stmts, keep=set(keep))
        n_instr = sum(1 for l in minimal.splitlines() if l.strip() and not l.strip().endswith(":")
                      and not l.strip().startswith(("#", ".")))
        print(f"minimal: {len(keep)} of {len(stmts)} statements ({calls[0]} trial runs), "
              f"~{n_instr} instructions incl. {len(init)} init")
    out = a.out or os.path.join(VERIF, f"build/shrunk_seed{a.seed}.S")
    open(out, "w").write(minimal)
    print(f"written {out}")
    print("\n".join(l for l in minimal.splitlines() if not l.strip().startswith("li x") ))


if __name__ == "__main__":
    main()
