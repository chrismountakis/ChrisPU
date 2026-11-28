#!/usr/bin/env python3
"""ChrisPU vs Spike: run each test on both, compare the committed instruction streams.

    cosim.py [--sim PATH] [--base 0x80000000] [--tests DIR] [name-substring ...]

For each retired instruction (in order) it compares:
    pc, instruction word, destination register, destination value
Spike is the reference. It does not log writes to x0, so "no write" and "write to x0" are equal.
Both sides run the SAME ELF at BASE (see build_tests.py), so no address rebasing is needed.

Result per test:
  PASS     identical streams, same length
  FAIL     first difference is printed with the preceding retires
  SKIP     the DUT could not run the whole test (needs LSU / unimplemented opcode) but every
           instruction it did retire matches Spike
"""
import argparse
import glob
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
VERIF = os.path.dirname(HERE)

SPIKE_LINE = re.compile(r"^core\s+\d+:\s+\d+\s+0x([0-9a-f]+)\s+\(0x([0-9a-f]+)\)(.*)$")
SPIKE_REG = re.compile(r"(?<![A-Za-z0-9_])x(\d+)\s+0x([0-9a-f]+)")
SPIKE_MEM = re.compile(r"mem\s+0x([0-9a-f]+)(?:\s+0x([0-9a-f]+))?")

# Tests ChrisPU is known not to pass: reported as XFAIL, and as XPASS if one ever starts passing
EXPECTED_FAIL = {
    "rv32ui-fence_i": "Zifencei is not implemented",
    "rv32ui-ma_data": "misaligned loads/stores are not supported",
}


def parse_dut(path):
    rows, end = [], {}
    for line in open(path):
        line = line.strip()
        if line.startswith("# end"):
            end = dict(kv.split("=") for kv in line[6:].split())
        elif line and not line.startswith("#"):
            f = [int(x, 16) for x in line.split()]
            row = dict(order=f[0], pc=f[1], insn=f[2], rs1=f[3], rs1v=f[4], rs2=f[5], rs2v=f[6],
                       rd=f[7], rdv=f[8], npc=f[9])
            if len(f) >= 15:   # memory fields of the RVFI record
                row.update(maddr=f[10], rmask=f[11], wmask=f[12], mrdata=f[13], mwdata=f[14])
            rows.append(row)
    return rows, end


def parse_spike(text):
    rows = []
    for line in text.splitlines():
        m = SPIKE_LINE.match(line)
        if not m:
            continue
        rd, rdv = 0, 0
        w = SPIKE_REG.search(m.group(3))
        if w and int(w.group(1)) != 0:
            rd, rdv = int(w.group(1)), int(w.group(2), 16)
        row = dict(pc=int(m.group(1), 16), insn=int(m.group(2), 16), rd=rd, rdv=rdv)
        mm = SPIKE_MEM.search(m.group(3))
        if mm:
            row["maddr"] = int(mm.group(1), 16)
            if mm.group(2) is not None:
                row["mval"] = int(mm.group(2), 16)   # store data, already cut to the access size
        rows.append(row)
    return rows


def disasm(insns):
    """Disassemble with spike-dasm; falls back to the raw word."""
    try:
        inp = "".join(f"DASM({i:08x})\n" for i in insns)
        out = subprocess.run(["spike-dasm", "--isa=rv32im"], input=inp, capture_output=True, text=True, timeout=10)
        lines = out.stdout.splitlines()
        if len(lines) == len(insns):
            return [" ".join(l.split()) for l in lines]
    except Exception:
        pass
    return [f"{i:08x}" for i in insns]


def compare(dut, ref):
    """Returns (index, reason) of the first difference, or (None, '') if one is a clean prefix/equal."""
    for i in range(min(len(dut), len(ref))):
        d, r = dut[i], ref[i]
        if d["pc"] != r["pc"]:
            return i, f"pc: ChrisPU {d['pc']:#x}, Spike {r['pc']:#x}"
        if d["insn"] != r["insn"]:
            return i, f"instruction word: ChrisPU {d['insn']:#010x}, Spike {r['insn']:#010x}"
        if d["rd"] != r["rd"]:
            return i, f"destination: ChrisPU x{d['rd']}, Spike x{r['rd']}"
        if d["rd"] != 0 and d["rdv"] != r["rdv"]:
            return i, f"x{d['rd']} value: ChrisPU {d['rdv']:#010x}, Spike {r['rdv']:#010x}"
        if "maddr" in r:
            if not (d.get("rmask", 0) or d.get("wmask", 0)):
                return i, f"memory access at {r['maddr']:#x} in Spike, none in ChrisPU"
            if d["maddr"] != r["maddr"]:
                return i, f"memory address: ChrisPU {d['maddr']:#x}, Spike {r['maddr']:#x}"
            if "mval" in r:   # store: compare the data bytes that are written
                size = 1 << ((d["insn"] >> 12) & 3)
                val = (d["mwdata"] >> (8 * (d["maddr"] & 3))) & ((1 << (8 * size)) - 1)
                if val != r["mval"]:
                    return i, f"store data at {r['maddr']:#x}: ChrisPU {val:#x}, Spike {r['mval']:#x}"
        elif d.get("rmask", 0) or d.get("wmask", 0):
            return i, f"memory access at {d['maddr']:#x} in ChrisPU, none in Spike"
    return None, ""


def report(name, i, reason, dut, ref, ctx=6):
    lo = max(0, i - ctx)
    idx = list(range(lo, min(len(dut), i + 1)))
    words = disasm([dut[k]["insn"] for k in idx])
    print(f"--- {name}: first difference at retire #{i}: {reason}")
    for k, text in zip(idx, words):
        d = dut[k]
        r = ref[k] if k < len(ref) else None
        wr = f"x{d['rd']}={d['rdv']:#x}" if d["rd"] else "-"
        rr = (f"x{r['rd']}={r['rdv']:#x}" if r["rd"] else "-") if r else "(none)"
        mark = ">>" if k == i else "  "
        print(f"  {mark} #{k:<5d} pc {d['pc']:#010x}  {text:28s} ChrisPU {wr:18s} Spike {rr}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--sim", default=os.path.join(VERIF, "build/obj_cosim/VChrisPU"))
    ap.add_argument("--base", default="0x80000000")
    ap.add_argument("--tests", default=os.path.join(VERIF, "build/tests"))
    ap.add_argument("--out", default=os.path.join(VERIF, "build/cosim_logs"))
    ap.add_argument("--cycles", type=int, default=400000)
    ap.add_argument("--hostile", action="store_true", help="simulator has the hostile cache: pass its plusargs")
    ap.add_argument("--spike", default=os.path.join(VERIF, "build/spike/bin/spike"))
    ap.add_argument("filters", nargs="*")
    a = ap.parse_args()

    os.makedirs(a.out, exist_ok=True)
    os.environ["PATH"] = os.path.dirname(a.spike) + os.pathsep + os.environ["PATH"]
    elfs = sorted(glob.glob(os.path.join(a.tests, "*.elf")))
    if a.filters:
        elfs = [e for e in elfs if any(f in os.path.basename(e) for f in a.filters)]
    if not elfs:
        sys.exit(f"no ELFs in {a.tests}: run 'make -C verif tests'")

    counts, failures = {}, []
    for elf in elfs:
        name = os.path.basename(elf)[:-4]
        binp, dlog = elf[:-4] + ".bin", os.path.join(a.out, name + ".dut.log")

        extra = ["+SEED=1", "+verilator+rand+reset+2", "+verilator+seed+1"] if a.hostile else []
        r = subprocess.run([a.sim, binp, dlog, str(a.cycles), a.base, *extra], capture_output=True, text=True, timeout=300)
        if r.returncode:
            status, note = "FAIL", f"simulator exited {r.returncode}"
            counts[status] = counts.get(status, 0) + 1
            print(f"{status:5s} {name:22s} {note}")
            continue
        dut, end = parse_dut(dlog)
        if end.get("status") == "assert":
            m = re.search(r"Assertion failed in (\S+?):", r.stdout + r.stderr)
            counts["FAIL"] = counts.get("FAIL", 0) + 1
            failures.append((name, len(dut), "SVA assertion " + (m.group(1) if m else "?"), dut, []))
            print(f"FAIL  {name:22s} SVA assertion {m.group(1) if m else '?'} (after {len(dut)} retires)")
            continue

        # Cap Spike a little past what the DUT retired: enough to see whether Spike would continue
        cap = len(dut) + 64
        try:
            sp = subprocess.run([a.spike, "--isa=rv32im", f"-m{a.base}:0x100000", f"--pc={a.base}",
                                 f"--instructions={cap}", "--log-commits", elf],
                                capture_output=True, text=True, timeout=60)
            sp_text = sp.stderr + sp.stdout
        except subprocess.TimeoutExpired as e:
            sp_text = (e.stderr or b"").decode() if isinstance(e.stderr, bytes) else (e.stderr or "")
        open(os.path.join(a.out, name + ".spike.log"), "w").write(sp_text)
        ref = parse_spike(sp_text)

        i, why = compare(dut, ref)
        finished = end.get("status") == "done"
        if i is None and finished and len(dut) != len(ref) and len(ref) <= cap - 1:
            # Both streams agree but one ended earlier
            i = min(len(dut), len(ref))
            why = f"length: ChrisPU retired {len(dut)}, Spike {len(ref)}"
        elif i is None and finished and len(ref) >= cap:
            i, why = len(dut), f"ChrisPU halted after {len(dut)} but Spike keeps going"

        late = int(end.get("late_commits", 0) or 0)
        if i is None and late:
            i, why = len(dut) - late, f"{late} instruction(s) committed after the halt flag rose"
        elif i is None and end.get("status") == "illegal":
            i, why = len(dut), f"stopped on an illegal instruction after {len(dut)} retires"
        elif i is None and end.get("status") in ("stuck", "timeout"):
            i, why = len(dut), f"{end.get('status')}: no clean halt after {len(dut)} retires"

        if i is not None and name in EXPECTED_FAIL:
            status, note = "XFAIL", f"{EXPECTED_FAIL[name]} ({why})"
        elif i is not None:
            status, note = "FAIL", why
            failures.append((name, i, why, dut, ref))
        elif name in EXPECTED_FAIL:
            status, note = "XPASS", f"{name} passed, remove it from EXPECTED_FAIL"
            failures.append((name, len(dut), note, dut, ref))
        else:
            status, note = "PASS", f"{len(dut)} instructions match"
        counts[status] = counts.get(status, 0) + 1
        print(f"{status:5s} {name:22s} {note}")

    print("SUMMARY " + "  ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    for name, i, why, dut, ref in failures[:5]:
        if why.startswith("SVA"):
            continue
        print()
        report(name, i, why, dut, ref)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
