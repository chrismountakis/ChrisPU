#!/usr/bin/env python3
"""Run every riscv-test binary on the RVFI build and check the retire log.

    run_rvfi.py [--sim PATH] [--tests DIR] [--out DIR] [name-substring ...]

Result per test:
  PASS     finished (done_flag), every RVFI self-check held, and the test did not report FAIL itself
  FAIL     finished but a self-check failed (this is a tap or core bug: look at the message)
  NOHALT   no halt within the cycle limit (expected for tests that need the LSU)
  UNSUPP   halted on an instruction the core does not implement
"""
import argparse
import glob
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
VERIF = os.path.dirname(HERE)

ap = argparse.ArgumentParser()
ap.add_argument("--sim", default=os.path.join(VERIF, "build/obj_rvfi/VChrisPU"))
ap.add_argument("--tests", default=os.environ.get(
    "ISA_DIR", os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "sw", "build")))
ap.add_argument("--out", default=os.path.join(VERIF, "build/rvfi_logs"))
ap.add_argument("--cycles", type=int, default=20000)
ap.add_argument("--base", default="0", help="address the tests are linked at (sim must be built with the same CHRISPU_ENTRY)")
ap.add_argument("filters", nargs="*")
args = ap.parse_args()

os.makedirs(args.out, exist_ok=True)
bins = sorted(glob.glob(os.path.join(args.tests, "*.bin")))
if args.filters:
    bins = [b for b in bins if any(f in os.path.basename(b) for f in args.filters)]
if not bins:
    sys.exit(f"no .bin files in {args.tests}")

counts, rows = {}, []
for b in bins:
    name = os.path.basename(b)[:-4]
    log = os.path.join(args.out, name + ".log")
    r = subprocess.run([args.sim, b, log, str(args.cycles), args.base], capture_output=True, text=True, timeout=300)
    if r.returncode != 0:
        status, msg = "FAIL", f"simulator exited {r.returncode}: {r.stderr.strip()[:120]}"
    else:
        c = subprocess.run([sys.executable, os.path.join(HERE, "check_rvfi.py"), b, log, args.base],
                           capture_output=True, text=True)
        msg = (c.stdout + c.stderr).strip()
        status = {0: "PASS", 1: "FAIL"}.get(c.returncode)
        if status is None:
            status = "UNSUPP" if "status=illegal" in msg else "NOHALT"
    counts[status] = counts.get(status, 0) + 1
    rows.append((name, status, msg))

for name, status, msg in rows:
    print(f"{status:7s} {name:22s} {msg if status != 'PASS' else msg.split(',')[0]}")
print("SUMMARY " + "  ".join(f"{k}={v}" for k, v in sorted(counts.items())))
sys.exit(1 if counts.get("FAIL") else 0)
