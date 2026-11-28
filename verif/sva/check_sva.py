#!/usr/bin/env python3
"""Full check of the SVA assertions in chrispu_sva.sv.
    check_sva.py [--workloads N] [--jobs J]
A property that passes tells you little: it may simply never have been triggered. For every
assertion this script proves three things.

  1. CLEAN     the assertion does not fire on any workload (riscv-tests + random programs)
  2. TRIGGERED its antecedent is actually reached, and the signals it names are live
  3. FIRES     with its required outcome forced to false it reports a failure, naming itself

(2) and (3) are one experiment. A copy of the SVA file is made in which each assertion
    `A |-> C`      becomes  `A |-> (sva_force == K ? 1'b0 : C)`
    `P` (no antecedent) becomes `(sva_force == K ? 1'b0 : P)`
and the model is built once. Running with +sva_force=K must then stop with
"Assertion failed in ...<name>". If A is never true on the workloads, the forced check never
fires: that assertion is VACUOUS on this stimulus and is reported as a failure of the flow.
The real sva/chrispu_sva.sv is never modified. Cover-property hit counts: `make cov-regress cov-report`.
"""
import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
VERIF = os.path.dirname(HERE)
ROOT = os.path.dirname(VERIF)
BASE = "0x80000000"


def balanced(s, i):
    """s[i] == '(' -> index of the matching ')'."""
    d = 0
    for j in range(i, len(s)):
        if s[j] == "(":
            d += 1
        elif s[j] == ")":
            d -= 1
            if d == 0:
                return j
    raise ValueError("unbalanced parentheses")


def split_implication(body):
    """Top-level (depth 0) `|->` or `|=>`: returns (antecedent, op, consequent) or None."""
    d = 0
    for i in range(len(body) - 2):
        c = body[i]
        d += (c == "(") - (c == ")")
        if d == 0 and body[i:i + 3] in ("|->", "|=>"):
            return body[:i], body[i:i + 3], body[i + 3:]
    return None


def transform(src):
    """Returns (forced source text, list of (index, module, assertion name, kind))."""
    mods = [(m.start(), m.group(1)) for m in re.finditer(r"^module\s+(\w+)\s*\(", src, re.M)]
    out, pos, table = [], 0, []
    for m in re.finditer(r"(\w+)\s*:\s*assert\s+property\s*\(", src):
        name = m.group(1)
        open_i = m.end() - 1
        close_i = balanced(src, open_i)
        inner = src[open_i + 1:close_i]
        hdr = re.match(r"\s*@\(posedge clk\)\s*(disable iff \(rst\))?\s*", inner)
        head, body = inner[:hdr.end()], inner[hdr.end():]
        k = len(table)
        mod = [n for s, n in mods if s < m.start()][-1]
        imp = split_implication(body)
        if imp:
            ante, op, cons = imp
            new = f"{ante}{op} (sva_force == {k} ? 1'b0 : ({cons}))"
            kind = "implication"
        else:
            new = f"(sva_force == {k} ? 1'b0 : ({body}))"
            kind = "invariant"
        table.append((k, mod, name, kind))
        out.append(src[pos:open_i + 1] + head + new)
        pos = close_i
    out.append(src[pos:])
    text = "".join(out)

    # every module gets the plusarg
    def add_var(m):
        j = balanced(text, m.end() - 1)
        k = text.index(";", j)
        return None, k

    res, last = [], 0
    for m in re.finditer(r"^module\s+\w+\s*\(", text, re.M):
        _, k = add_var(m)
        res.append(text[last:k + 1])
        res.append('\n    int sva_force;\n    initial if (!$value$plusargs("sva_force=%d", sva_force)) sva_force = -1;')
        last = k + 1
    res.append(text[last:])
    return "".join(res), table


def build(work, forced_sv):
    obj = os.path.join(work, "obj")
    files = [os.path.join(ROOT, l.strip()) for l in open(os.path.join(VERIF, "rtl.f"))
             if l.strip() and not l.startswith("//")]
    cmd = ["verilator", "--cc", "--exe", "--build", "-j", "8", "--sv", "-Wno-fatal", "-Wno-lint", "-Wno-style",
           "+define+RVFI", "+define+SVA", "--assert", "--no-timing", f"+define+CHRISPU_ENTRY=32'h{BASE[2:]}",
           "--top-module", "ChrisPU", "--Mdir", obj, "-o", "VChrisPU", *files,
           os.path.join(VERIF, "rvfi/rvfi_tap.sv"), forced_sv, os.path.join(VERIF, "cosim/tb_main.cpp")]
    r = subprocess.run(cmd, capture_output=True, text=True)
    open(os.path.join(work, "build.log"), "w").write(r.stdout + r.stderr)
    if r.returncode:
        sys.exit("verilator build of the forced model failed:\n" + (r.stdout + r.stderr)[-2500:])
    return os.path.join(obj, "VChrisPU")


def workloads(n, work):
    """Random programs (kept by regress) plus every riscv-test / directed binary."""
    wd = os.path.join(work, "progs")
    shutil.rmtree(wd, ignore_errors=True)
    r = subprocess.run([sys.executable, os.path.join(VERIF, "gen/regress.py"), "--seeds", str(n), "--start", "7000",
                        "--len", "300", "--keep-all", "--out", wd, "--base", BASE],
                       capture_output=True, text=True)
    if r.returncode:
        sys.exit("workload regression failed (the real SVA fired?):\n" + r.stdout[-1500:] + r.stderr[-500:])
    rnd = sorted(glob.glob(os.path.join(wd, "seed_*/prog.bin")))
    tests = sorted(glob.glob(os.path.join(VERIF, "build/tests/*.bin")))
    if not tests:
        sys.exit("no test binaries: run 'make -C verif tests' first")
    return rnd + tests


def run_sim(sim, binp, force, out):
    args = [sim, binp, out, "150000", BASE]
    if force is not None:
        args.append(f"+sva_force={force}")
    r = subprocess.run(args, capture_output=True, text=True, timeout=300)
    m = re.search(r"Assertion failed in (\S+?):", r.stdout + r.stderr)
    return (m.group(1) if m else None), r


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workloads", type=int, default=24, help="random programs to use")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    a = ap.parse_args()

    work = os.path.join(VERIF, "build/sva_check")
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    src = open(os.path.join(HERE, "chrispu_sva.sv")).read()
    forced, table = transform(src)
    fsv = os.path.join(work, "chrispu_sva_force.sv")
    open(fsv, "w").write(forced)
    n_cov = len(re.findall(r"\bcover\s+property", src))
    print(f"{len(table)} assertions, {n_cov} cover properties in sva/chrispu_sva.sv")
    print("building the forceable model ...")
    sim = build(work, fsv)
    progs = workloads(a.workloads, work)
    print(f"{len(progs)} workloads ({a.workloads} random programs + riscv-tests and directed tests)\n")

    # 1. CLEAN: no force, nothing may fire anywhere
    bad = []
    log = os.path.join(work, "clean.log")
    for b in progs:
        name, r = run_sim(sim, b, None, log)
        if name or r.returncode:
            bad.append((os.path.relpath(b, VERIF), name))
    print(f"[1] CLEAN     unforced model, {len(progs)} workloads: " +
          ("no assertion fired" if not bad else f"{len(bad)} FAILED, first {bad[0]}"))

    # 2+3. TRIGGERED / FIRES, one forced run per assertion
    def force_one(row):
        k, mod, name, kind = row
        lg = os.path.join(work, f"f{k}.log")
        for b in progs:
            fired, r = run_sim(sim, b, k, lg)
            if fired:
                return row, fired, os.path.basename(os.path.dirname(b)) or os.path.basename(b)
        return row, None, ""

    with ThreadPoolExecutor(max_workers=a.jobs) as ex:
        res = list(ex.map(force_one, table))

    print(f"\n[2,3] forced-failure check, one line per assertion")
    print(f"{'#':>3s} {'module':18s} {'assertion':22s} {'kind':12s} result")
    nfire = nwrong = 0
    for (k, mod, name, kind), fired, where in res:
        if fired is None:
            status = "VACUOUS: never triggered, forced failure did not fire"
        elif not fired.endswith(name):
            status = f"WRONG: fired {fired}"
            nwrong += 1
        else:
            status = f"fires  (first on {where})"
            nfire += 1
        print(f"{k:3d} {mod:18s} {name:22s} {kind:12s} {status}")
    vac = len(table) - nfire - nwrong
    print(f"\nSUMMARY  assertions={len(table)}  fire-when-forced={nfire}  vacuous={vac}  wrong-name={nwrong}  "
          f"clean-failures={len(bad)}")
    return 0 if (nfire == len(table) and not bad) else 1


if __name__ == "__main__":
    sys.exit(main())
