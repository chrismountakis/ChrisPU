#!/usr/bin/env python3
"""Summarise Verilator code coverage for ChrisPU.

    covreport.py <cov-dir or merged.dat> [file-substring ...] [--holes N]

Prints, per RTL file, line-coverage points and toggle-coverage points hit/total. With file
substrings, also lists the uncovered LINE points of those files with the source text, which is
the useful part: each one is RTL the stimulus never reached (a missing test, or dead code).

How to read it:
  line   : was this block of RTL executed at least once?
  toggle : did each bit of each signal go 0->1 and 1->0? (a signal stuck at one value means
           some behaviour was never stimulated; wide data buses are expected to be ~100%)
Excluded: verification code (rvfi_tap.sv) and the harness.
"""
import argparse
import collections
import os
import re
import sys

SKIP = ("rvfi_tap.sv",)


def parse(path):
    pts = []
    pat = re.compile(r"^C '(.*)' (\d+)\s*$")
    for line in open(path, errors="replace"):
        m = pat.match(line)
        if not m:
            continue
        body, count = m.group(1), int(m.group(2))
        f = {}
        for part in body.split("\x01"):
            if "\x02" in part:
                k, v = part.split("\x02", 1)
                f[k] = v
        pts.append((f.get("f", "?"), int(f.get("l", 0) or 0), f.get("t", "?"), f.get("o", ""), count,
                    f.get("h", ""), f.get("page", "")))
    return pts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path")
    ap.add_argument("files", nargs="*")
    ap.add_argument("--holes", type=int, default=40)
    a = ap.parse_args()
    path = a.path
    if os.path.isdir(path):
        path = os.path.join(path, "merged.dat")
    if not os.path.exists(path):
        sys.exit(f"no coverage data at {path}: run 'make -C verif cov-regress' first")

    pts = [p for p in parse(path) if not any(s in p[0] for s in SKIP)]
    stats = collections.defaultdict(lambda: collections.defaultdict(lambda: [0, 0]))
    for f, l, t, o, c, h, pg in pts:
        st = stats[os.path.relpath(f, os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))) if f.startswith("/") else f][t]
        st[1] += 1
        st[0] += c > 0

    print(f"{'file':32s} {'line':>14s} {'toggle':>16s}")
    tl = [0, 0]
    tt = [0, 0]
    for f in sorted(stats):
        l, t = stats[f].get("line", [0, 0]), stats[f].get("toggle", [0, 0])
        tl[0] += l[0]; tl[1] += l[1]; tt[0] += t[0]; tt[1] += t[1]
        lp = f"{l[0]}/{l[1]} {100.0 * l[0] / l[1]:.0f}%" if l[1] else "-"
        tp = f"{t[0]}/{t[1]} {100.0 * t[0] / t[1]:.0f}%" if t[1] else "-"
        print(f"{f:32s} {lp:>14s} {tp:>16s}")
    print(f"{'TOTAL':32s} {tl[0]}/{tl[1]} {100.0 * tl[0] / max(tl[1], 1):.1f}%   "
          f"{tt[0]}/{tt[1]} {100.0 * tt[0] / max(tt[1], 1):.1f}%")

    # ---- cover property hits (SVA vacuity check) --------------------------------------------------
    user = collections.defaultdict(lambda: [0, 0])      # cover name -> [total hits, instances]
    for f, l, t, o, c, h, pg in pts:
        if t == "user" or pg.startswith("v_user"):
            name = h.split(".")[-1] if h else o
            name = re.sub(r"\[\d+\]", "", name)
            mod = h.split(".")[-2] if h and "." in h else ""
            key = (re.sub(r"\[\d+\]", "", mod), name)
            user[key][0] += c
            user[key][1] += 1
    if user:
        print(f"\ncover property hits ({len(user)} distinct covers; 0 = the matching assertion is vacuous):")
        zero = [k for k, v in user.items() if v[0] == 0]
        for (mod, name), (hits, inst) in sorted(user.items()):
            mark = "  <-- NEVER HIT" if hits == 0 else ""
            print(f"  {mod:22s} {name:24s} {hits:>10d}  ({inst} inst){mark}")
        print(f"  never hit: {len(zero)} of {len(user)}")

    for sub in a.files:
        print(f"\n--- uncovered line points matching '{sub}' ---")
        shown = 0
        seen = set()
        for f, l, t, o, c, h, pg in sorted(pts):
            if t != "line" or c > 0 or sub not in f or (f, l) in seen:
                continue
            seen.add((f, l))
            try:
                text = open(f).read().splitlines()[l - 1].strip()
            except Exception:
                text = "?"
            print(f"  {os.path.basename(f)}:{l:<4d} {text[:100]}")
            shown += 1
            if shown >= a.holes:
                print("  ...")
                break
        if not shown:
            print("  (none)")


if __name__ == "__main__":
    main()
