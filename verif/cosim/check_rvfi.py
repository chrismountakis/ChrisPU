#!/usr/bin/env python3
"""Self-consistency checks on one RVFI retire log (no reference model needed).

    check_rvfi.py test.bin retire.log [base]

Checks, per retired instruction n:
  1. order is n (contiguous from 0) and the first pc is 0
  2. insn equals the word in the binary at pc
  3. pc chain: pc_wdata of n equals pc_rdata of n+1
  4. register numbers match the encoding (rs1/rs2/rd, or 0 when the opcode does not use them)
  5. replaying the retired writes into a shadow register file reproduces rs1_rdata/rs2_rdata
  6. x0 is never written (rd == 0 implies rd_wdata == 0)
  7. the program's own verdict: the riscv-tests fail stub sets x31 = -1 (gp = failing case)
Checks 1-6 do NOT prove rd_wdata is the architecturally correct result (a wrong but consistent
result passes them): that is the Spike comparison. Check 7 only catches what the test itself checks.

A run that retires nothing fails unless the program's first word is the halt word.

Exit code 0 = all checks passed, 1 = a check failed, 2 = bad log / run did not finish.
"""
import sys

# opcode -> (uses_rs1, uses_rs2, writes_rd)
OPCODES = {
    0x37: (0, 0, 1),  # LUI
    0x17: (0, 0, 1),  # AUIPC
    0x6F: (0, 0, 1),  # JAL
    0x67: (1, 0, 1),  # JALR
    0x63: (1, 1, 0),  # BRANCH
    0x03: (1, 0, 1),  # LOAD
    0x23: (1, 1, 0),  # STORE
    0x13: (1, 0, 1),  # OP-IMM
    0x33: (1, 1, 1),  # OP
    0x0F: (0, 0, 0),  # FENCE
}


def load_words(path):
    data = open(path, "rb").read()
    data += b"\x00" * (-len(data) % 4)
    return [int.from_bytes(data[i:i + 4], "little") for i in range(0, len(data), 4)]


def main(binpath, logpath, base=0):
    words = load_words(binpath)
    rows, end = [], None
    for line in open(logpath):
        line = line.strip()
        if line.startswith("# end"):
            end = dict(kv.split("=") for kv in line[6:].split())
        elif line and not line.startswith("#"):
            rows.append([int(x, 16) for x in line.split()])
    if end is None:
        print("no '# end' line in log")
        return 2
    if end["status"] != "done":
        print(f"run did not finish cleanly: status={end['status']} after {end['cycles']} cycles")
        return 2

    regs = [0] * 32
    errors = []

    def err(n, msg):
        errors.append(f"retire #{n}: {msg}")

    prev_next = base  # entry point
    for n, row in enumerate(rows):
        order, pc, insn, rs1, rs1v, rs2, rs2v, rd, rdv, npc = row[:10]
        if order != n:
            err(n, f"order {order} != {n}")
        if pc != prev_next:
            err(n, f"pc {pc:#x} but previous instruction said next pc {prev_next:#x}")
        img = words[(pc - base) >> 2] if 0 <= pc - base and ((pc - base) >> 2) < len(words) else 0
        if insn != img:
            err(n, f"insn {insn:#010x} != image word {img:#010x} at pc {pc:#x}")

        use1, use2, wrd = OPCODES.get(insn & 0x7F, (None, None, None))
        if use1 is None:
            err(n, f"opcode {insn & 0x7F:#x} is not in the RV32IM set (insn {insn:#010x})")
        else:
            exp1 = (insn >> 15) & 31 if use1 else 0
            exp2 = (insn >> 20) & 31 if use2 else 0
            expd = (insn >> 7) & 31 if wrd else 0
            if rs1 != exp1: err(n, f"rs1_addr {rs1} != {exp1} (insn {insn:#010x})")
            if rs2 != exp2: err(n, f"rs2_addr {rs2} != {exp2} (insn {insn:#010x})")
            if rd != expd:  err(n, f"rd_addr {rd} != {expd} (insn {insn:#010x})")

        if rs1v != regs[rs1]:
            err(n, f"rs1_rdata x{rs1}={rs1v:#x}, shadow regfile has {regs[rs1]:#x} (pc {pc:#x})")
        if rs2v != regs[rs2]:
            err(n, f"rs2_rdata x{rs2}={rs2v:#x}, shadow regfile has {regs[rs2]:#x} (pc {pc:#x})")
        if rd == 0 and rdv != 0:
            err(n, f"x0 written with {rdv:#x}")
        if rd != 0:
            regs[rd] = rdv
        prev_next = npc
        if len(errors) >= 10:
            break

    if regs[31] == 0xFFFFFFFF:
        errors.append(f"test program reported FAIL itself (x31=-1), failing case gp={regs[3]}")

    if not rows and words and words[0] != 0:
        errors.append("nothing retired, but the program does not start with the halt word")

    if int(end["retired"]) != len(rows):
        errors.append(f"log has {len(rows)} retires but harness counted {end['retired']}")

    if errors:
        print("FAIL " + " | ".join(errors[:3]) + (f" (+{len(errors) - 3} more)" if len(errors) > 3 else ""))
        return 1
    print(f"ok  {len(rows)} retires, {end['cycles']} cycles, final pc chain -> {prev_next:#x}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        print(__doc__)
        sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2], int(sys.argv[3], 0) if len(sys.argv) == 4 else 0))
