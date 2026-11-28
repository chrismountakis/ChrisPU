#!/usr/bin/env python3
"""Random regression: generate N programs, run each on ChrisPU and Spike, compare, report.

    regress.py [--seeds 200] [--start 0] [--len 200] [--profile NAME] [--jobs 8]
               [--sim PATH] [--cov] [--keep-all]

Per seed: generate prog.S -> assemble at 0x80000000 -> ChrisPU (retire log) -> Spike (commit log)
-> compare (pc, instruction, rd, 32-bit value) -> functional coverage from the retire log.
A seed FAILS when: the streams differ, ChrisPU hangs or halts on an illegal instruction, the
streams differ in length, an SVA assertion fires, or the generator/assembler broke.
Passing seeds are deleted; failing seeds are kept in <out>/seed_<n>/ (prog.S, elf, both logs).
Reproduce one seed:  gen_prog.py --seed N --profile P --len L
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
VERIF = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(VERIF, "cosim"))
import cosim as cs          # noqa: E402  (parse_dut, parse_spike, compare, report)
import fcov                 # noqa: E402
import gen_prog             # noqa: E402

CC = "riscv64-elf-gcc"
CFLAGS = ["-march=rv32im_zifencei", "-mabi=ilp32", "-nostdlib", "-nostartfiles", "-static"]


def ensure_link_script(base):
    path = os.path.join(VERIF, "build/regress_link.ld")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(
        f'OUTPUT_ARCH("riscv")\nENTRY(_start)\nSECTIONS\n{{\n  . = {base};\n'
        "  .text : { *(.text.init) *(.text) *(.text.*) }\n  . = ALIGN(0x1000);\n"
        "  .data : { *(.data) *(.data.*) *(.sdata) *(.sdata.*) *(.bss) *(.sbss) }\n}\n")
    return path


def plusargs(a, seed):
    """Hostile cache: a different random stream and random initial state per seed; every 4th seed
    mostly misses with long latency (the nastiest case for the retry paths)."""
    if not a["hostile"]:
        return []
    args = [f"+SEED={seed + 1}", "+verilator+rand+reset+2", f"+verilator+seed+{seed + 1}"]
    if seed % 4 == 3:
        args += ["+HIT_PCT=20", "+MISS_PCT=60", "+LAT_MAX=16"]
    return args


def run_seed(job):
    seed, profile, length, a = job
    d = os.path.join(a["out"], f"seed_{seed}")
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    res = dict(seed=seed, profile=profile, status="FAIL", reason="", retires=0, cycles=0, bins=[], br=0, br_taken=0)
    try:
        prof, init, stmts = gen_prog.build(seed, profile, length)
        src = os.path.join(d, "prog.S")
        open(src, "w").write(gen_prog.render(prof, seed, init, stmts))
        elf = os.path.join(d, "prog.elf")
        r = subprocess.run([CC, *CFLAGS, "-T" + a["ld"], src, "-o", elf], capture_output=True, text=True)
        if r.returncode:
            res["reason"] = "GENERATOR/ASSEMBLER: " + r.stderr.strip()[:200]
            return res
        binp = os.path.join(d, "prog.bin")
        subprocess.run(["riscv64-elf-objcopy", "-O", "binary", elf, binp], check=True)
        # The core's data memory is a 16 KB window at the image base: the buffer must fit in it
        nm = subprocess.run(["riscv64-elf-nm", elf], capture_output=True, text=True).stdout
        for line in nm.splitlines():
            f = line.split()
            if len(f) == 3 and f[2] == "dbuf" and int(f[0], 16) - int(a["base"], 0) + 256 > 16384:
                res["status"] = "BADPROG"
                res["reason"] = "GENERATOR: dbuf is outside the 16 KB data memory (program too long)"
                return res

        dlog = os.path.join(d, "dut.log")
        env = dict(os.environ)
        if a["cov"]:
            env["CHRISPU_COV"] = os.path.join(a["covdir"], f"seed_{seed}.dat")
        r = subprocess.run([a["sim"], binp, dlog, str(a["cycles"]), a["base"], *plusargs(a, seed)],
                           capture_output=True, text=True, timeout=600, env=env)
        sim_out = (r.stdout + r.stderr).strip()
        dut, end = cs.parse_dut(dlog) if os.path.exists(dlog) else ([], {})
        res["retires"], res["cycles"] = len(dut), int(end.get("cycles", 0) or 0)
        res["bins"] = sorted(fcov.cover(dut))
        brs = [r for r in dut if (r["insn"] & 0x7F) == 0x63]
        res["br"], res["br_taken"] = len(brs), sum(r["npc"] != r["pc"] + 4 for r in brs)

        if r.returncode != 0 or end.get("status") == "assert":
            import re as _re
            m = _re.search(r"Assertion failed in (\S+?):", sim_out)
            res["reason"] = "ASSERTION " + (m.group(1) if m else f"(simulator exited {r.returncode})") + f" after {len(dut)} retires"
            res["assertion"] = m.group(1).split(".")[-1] if m else ""
            return res

        cap = len(dut) + 64
        sp = subprocess.run([a["spike"], "--isa=rv32im", f"-m{a['base']}:0x100000", f"--pc={a['base']}",
                             f"--instructions={cap}", "--log-commits", elf],
                            capture_output=True, text=True, timeout=120)
        open(os.path.join(d, "spike.log"), "w").write(sp.stderr + sp.stdout)
        ref = cs.parse_spike(sp.stderr + sp.stdout)

        i, why = cs.compare(dut, ref)
        if i is None and end.get("status") == "timeout" and len(ref) >= cap:
            # The DUT never halted. Spike was only capped at len(dut)+64, so that proves nothing:
            # decide with an independent, much larger Spike run. If Spike halts on its own the
            # program is fine and the DUT HUNG (a real failure); if Spike also runs to the big cap
            # the PROGRAM does not terminate (generator bug).
            big = 400000
            sp2 = subprocess.run([a["spike"], "--isa=rv32im", f"-m{a['base']}:0x100000", f"--pc={a['base']}",
                                  f"--instructions={big}", "--log-commits", elf],
                                 capture_output=True, text=True, timeout=300)
            n2 = len(cs.parse_spike(sp2.stderr + sp2.stdout))
            if n2 >= big:
                res["status"] = "BADPROG"
                res["reason"] = f"GENERATOR: program does not terminate (Spike ran {n2} instructions, no halt)"
                return res
            # else: falls through to the HANG report below
        if i is None and int(end.get("late_commits", 0) or 0):
            i, why = len(dut), f"{end['late_commits']} instruction(s) committed after the halt flag rose"
        elif i is None and end.get("status") != "done":
            kind = {"timeout": "HANG", "illegal": "ILLEGAL", "stuck": "DEADLOCK"}.get(end.get("status"), end.get("status"))
            last = dut[-1]["npc"] if dut else 0
            i, why = len(dut), f"{kind}: ChrisPU stopped after {len(dut)} retires (next pc {last:#x}, status {end.get('status')})"
        elif i is None and len(dut) != len(ref):
            i, why = min(len(dut), len(ref)), f"length: ChrisPU retired {len(dut)}, Spike {len(ref)}"
        if i is not None:
            res["reason"] = f"retire #{i}: {why}"
            res["index"] = i
            # a compact report next to the program
            import io
            from contextlib import redirect_stdout
            buf = io.StringIO()
            with redirect_stdout(buf):
                cs.report(f"seed {seed}", i, why, dut, ref)
            open(os.path.join(d, "report.txt"), "w").write(buf.getvalue())
            return res
        res["status"] = "PASS"
        if not a["keep_all"]:
            shutil.rmtree(d, ignore_errors=True)
        return res
    except subprocess.TimeoutExpired as e:
        res["reason"] = f"TIMEOUT running {e.cmd[0]}"
        return res
    except Exception as e:   # a harness bug must not look like a pass
        res["reason"] = f"HARNESS ERROR: {type(e).__name__}: {e}"
        return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=200)
    ap.add_argument("--start", type=int, default=0)
    ap.add_argument("--len", type=int, default=200)
    ap.add_argument("--profile", choices=sorted(gen_prog.PROFILES))
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    ap.add_argument("--base", default="0x80000000")
    ap.add_argument("--sim", default=None)
    ap.add_argument("--cov", action="store_true", help="use the coverage-instrumented simulator and write .dat files")
    ap.add_argument("--cycles", type=int, default=150000)
    ap.add_argument("--out", default=os.path.join(VERIF, "build/regress"))
    ap.add_argument("--keep-all", action="store_true")
    ap.add_argument("--hostile", action="store_true", help="simulator has the hostile cache (make hostile-build)")
    ap.add_argument("--spike", default=os.path.join(VERIF, "build/spike/bin/spike"))
    a = ap.parse_args()

    if a.sim is None:
        a.sim = os.path.join(VERIF, "build/obj_cov/VChrisPU" if a.cov else
                             "build/obj_hostile/VChrisPU" if a.hostile else "build/obj_cosim/VChrisPU")
    if not os.path.exists(a.sim):
        sys.exit(f"simulator not built: {a.sim}  (make -C verif {'cov-build' if a.cov else 'cosim-build'})")
    os.makedirs(a.out, exist_ok=True)
    covdir = os.path.join(a.out, "cov")
    if a.cov:
        shutil.rmtree(covdir, ignore_errors=True)
        os.makedirs(covdir)
    cfg = dict(hostile=a.hostile, out=a.out, sim=a.sim, base=a.base, cycles=a.cycles, spike=a.spike, cov=a.cov, covdir=covdir,
               keep_all=a.keep_all, ld=ensure_link_script(a.base))

    profiles = sorted(gen_prog.PROFILES)
    jobs = []
    for s in range(a.start, a.start + a.seeds):
        prof = a.profile or profiles[s % len(profiles)]
        jobs.append((s, prof, a.len, cfg))

    results = []
    with ProcessPoolExecutor(max_workers=a.jobs) as ex:
        if not a.cov:
            results = list(ex.map(run_seed, jobs, chunksize=2))
        else:
            # coverage files are ~6 MB each: merge every batch into merged.dat and delete the pieces
            merged = os.path.join(covdir, "merged.dat")
            for k in range(0, len(jobs), 48):
                results += list(ex.map(run_seed, jobs[k:k + 48], chunksize=1))
                pieces = [os.path.join(covdir, f) for f in os.listdir(covdir)
                          if f.startswith("seed_") and f.endswith(".dat")]
                if pieces:
                    inputs = pieces + ([merged] if os.path.exists(merged) else [])
                    tmp = merged + ".new"
                    subprocess.run(["verilator_coverage", "-write", tmp, *inputs], check=True,
                                   capture_output=True)
                    os.replace(tmp, merged)
                    for f in pieces:
                        os.remove(f)

    # ---- report --------------------------------------------------------------------------------
    by_prof = {}
    for r in results:
        b = by_prof.setdefault(r["profile"], dict(n=0, fail=0, ret=0, cyc=0, br=0, brt=0))
        b["n"] += 1
        b["fail"] += r["status"] == "FAIL"
        b["bad"] = b.get("bad", 0) + (r["status"] == "BADPROG")
        b["ret"] += r["retires"]
        b["cyc"] += r["cycles"]
        b["br"] += r["br"]
        b["brt"] += r["br_taken"]
    print(f"{'profile':12s} {'seeds':>6s} {'pass':>6s} {'fail':>5s} {'badprg':>5s} {'instrs':>9s} {'IPC':>5s} {'branches':>9s} {'taken':>6s}")
    for p in sorted(by_prof):
        b = by_prof[p]
        ipc = b["ret"] / b["cyc"] if b["cyc"] else 0
        print(f"{p:12s} {b['n']:6d} {b['n'] - b['fail'] - b['bad']:6d} {b['fail']:5d} {b['bad']:5d} {b['ret']:9d} {ipc:5.2f} {b['br']:9d} {100.0 * b['brt'] / max(b['br'], 1):5.0f}%")
    fails = [r for r in results if r["status"] != "PASS"]
    tot_ret = sum(r["retires"] for r in results)
    nbad = sum(r["status"] == "BADPROG" for r in results)
    print(f"TOTAL        {len(results):6d} {len(results) - len(fails):6d} {len(fails) - nbad:5d} {nbad:5d} {tot_ret:9d}")

    hit = set()
    for r in results:
        hit |= set(r["bins"])
    text, holes = fcov.report(hit)
    print("\n" + text)
    summary = os.path.join(a.out, "summary.json")
    json.dump(dict(results=[{k: v for k, v in r.items() if k != "bins"} for r in results],
                   bins=sorted(hit)), open(summary, "w"))

    if fails:
        print(f"\n{len(fails)} FAILING seeds (kept in {a.out}/seed_<n>/):")
        for r in sorted(fails, key=lambda r: r["seed"])[:25]:
            print(f"  seed {r['seed']:5d} [{r['profile']:10s}] {r['reason'][:150]}")
        if len(fails) > 25:
            print(f"  ... and {len(fails) - 25} more (see {summary})")
    if a.cov:
        print(f"\ncoverage data: {covdir}/merged.dat  (report: make -C verif cov-report)")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
