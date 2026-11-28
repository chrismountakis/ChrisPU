#!/usr/bin/env python3
"""Build the riscv-tests (rv32ui, rv32um) linked at BASE, for both ChrisPU and Spike.

    build_tests.py [--sw DIR] [--out DIR] [--base 0x80000000]

Spike cannot have RAM at address 0 (its debug module is there), so the same ELF is run on both
sides at BASE: ChrisPU is built with +define+CHRISPU_ENTRY=BASE. Using one binary means
PC-dependent results (auipc, jal/jalr link values) need no rebasing.

--sw is the directory with Makefile, env/ (riscv_test.h, link.ld) and riscv-tests/.
"""
import argparse
import glob
import os
import subprocess
import sys

ap = argparse.ArgumentParser()
ap.add_argument("--sw", default=os.environ.get("SW_DIR", os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "sw")))
ap.add_argument("--out", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "../build/tests"))
ap.add_argument("--base", default="0x80000000")
ap.add_argument("--suites", nargs="*", default=["rv32ui", "rv32um"])
args = ap.parse_args()

CC, OBJCOPY = "riscv64-elf-gcc", "riscv64-elf-objcopy"
out = os.path.abspath(args.out)
os.makedirs(out, exist_ok=True)

# Same linker script as the project's, only the start address changes
ld = open(os.path.join(args.sw, "env/link.ld")).read()
marker = ". = 0x00000000;"
if marker not in ld:
    sys.exit(f"{marker!r} not found in env/link.ld: update build_tests.py")
ldpath = os.path.join(out, "link_base.ld")
open(ldpath, "w").write(ld.replace(marker, f". = {args.base};"))

n = 0
for suite in args.suites:
    for src in sorted(glob.glob(os.path.join(args.sw, "riscv-tests/isa", suite, "*.S"))):
        name = f"{suite}-{os.path.basename(src)[:-2]}"
        elf = os.path.join(out, name + ".elf")
        cmd = [CC, "-march=rv32im_zifencei", "-mabi=ilp32", "-nostdlib", "-nostartfiles", "-static",
               "-I" + os.path.join(args.sw, "env"),
               "-I" + os.path.join(args.sw, "riscv-tests/isa/macros/scalar"),
               "-T" + ldpath, src, "-o", elf]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            print(f"BUILD FAIL {name}: {r.stderr.strip()[:200]}")
            continue
        subprocess.run([OBJCOPY, "-O", "binary", elf, elf[:-4] + ".bin"], check=True)
        n += 1
# Hand-written directed tests (verif/tests/directed/*.S): same flags, same linker script
here = os.path.dirname(os.path.abspath(__file__))
for src in sorted(glob.glob(os.path.join(here, "../tests/directed/*.S"))):
    name = "directed-" + os.path.basename(src)[:-2]
    elf = os.path.join(out, name + ".elf")
    r = subprocess.run(["riscv64-elf-gcc", "-march=rv32im_zifencei", "-mabi=ilp32", "-nostdlib", "-nostartfiles",
                        "-static", "-T" + ldpath, src, "-o", elf], capture_output=True, text=True)
    if r.returncode:
        print(f"BUILD FAIL {name}: {r.stderr.strip()[:200]}")
        continue
    subprocess.run([OBJCOPY, "-O", "binary", elf, elf[:-4] + ".bin"], check=True)
    n += 1
print(f"built {n} tests at {args.base} into {out}")
