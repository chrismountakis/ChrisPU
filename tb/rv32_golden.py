import random
import os
from collections import deque

class RV32_GoldenModel:
    def __init__(self, history_len=40):
        self.regs = [0] * 32
        self.pc = 0
        # Rolling history of every instruction the golden model has executed,
        # so we can dump the exact lead-up to a mismatch instead of scrolling logs.
        self.history = deque(maxlen=history_len)

    def read_reg(self, rs):
        if rs == 0:
            return 0
        return self.regs[rs] & 0xFFFFFFFF

    def write_reg(self, rd, val):
        if rd != 0:
            self.regs[rd] = val & 0xFFFFFFFF

    def sext(self, val, bits):
        sign_bit = 1 << (bits - 1)
        return (val & (sign_bit - 1)) - (val & sign_bit)

    # RV32M: MUL/MULH* and DIV/REM with the spec's divide-by-zero and overflow results
    def m_op(self, funct3, a, b):
        sa, sb = self.sext(a, 32), self.sext(b, 32)
        ua, ub = a & 0xFFFFFFFF, b & 0xFFFFFFFF
        if funct3 == 0: return sa * sb
        if funct3 == 1: return (sa * sb) >> 32
        if funct3 == 2: return (sa * ub) >> 32
        if funct3 == 3: return (ua * ub) >> 32
        if funct3 == 4:   # DIV rounds toward zero
            if sb == 0: return -1
            q = abs(sa) // abs(sb)
            return -q if (sa < 0) != (sb < 0) else q
        if funct3 == 5: return 0xFFFFFFFF if ub == 0 else ua // ub
        if funct3 == 6:   # REM takes the dividend's sign
            if sb == 0: return sa
            r = abs(sa) % abs(sb)
            return -r if sa < 0 else r
        return ua if ub == 0 else ua % ub

    # Returns (rd, result)
    def execute_instruction(self, inst, pc):
        opcode = inst & 0x7F
        rd = (inst >> 7) & 0x1F
        rs1 = (inst >> 15) & 0x1F
        rs2 = (inst >> 20) & 0x1F
        funct3 = (inst >> 12) & 0x7
        funct7 = (inst >> 25) & 0x7F

        imm_i = self.sext((inst >> 20) & 0xFFF, 12)
        imm_u = (inst >> 12) & 0xFFFFF

        imm_b = self.sext(((inst >> 31) << 12) | (((inst >> 7) & 1) << 11) | (((inst >> 25) & 0x3F) << 5) | (((inst >> 8) & 0xF) << 1), 13)
        imm_j = self.sext(((inst >> 31) << 20) | (((inst >> 12) & 0xFF) << 12) | (((inst >> 20) & 1) << 11) | (((inst >> 21) & 0x3FF) << 1), 21)

        result = 0
        val1 = self.read_reg(rs1)
        val2 = self.read_reg(rs2)
        next_pc = pc + 4
        taken = None   # only meaningful for branches
        mnemonic = "UNKNOWN"

        if opcode == 0x37:  # LUI
            mnemonic = "LUI"
            result = imm_u << 12
        elif opcode == 0x17:  # AUIPC
            mnemonic = "AUIPC"
            result = pc + (imm_u << 12)
        elif opcode == 0x13:  # OP-IMM
            mnemonic = {0: "ADDI", 2: "SLTI", 3: "SLTIU", 4: "XORI",
                        6: "ORI", 7: "ANDI", 1: "SLLI", 5: "SRLI/SRAI"}.get(funct3, "OP-IMM?")
            if funct3 == 0:
                result = val1 + imm_i
            elif funct3 == 2:
                result = 1 if self.sext(val1, 32) < imm_i else 0
            elif funct3 == 3:
                result = 1 if (val1 & 0xFFFFFFFF) < (imm_i & 0xFFFFFFFF) else 0
            elif funct3 == 4:
                result = val1 ^ imm_i
            elif funct3 == 6:
                result = val1 | imm_i
            elif funct3 == 7:
                result = val1 & imm_i
            elif funct3 == 1:
                shamt = imm_i & 0x1F
                result = val1 << shamt
            elif funct3 == 5:
                shamt = imm_i & 0x1F
                if funct7 == 0:
                    result = (val1 & 0xFFFFFFFF) >> shamt
                elif funct7 == 0x20:
                    result = self.sext(val1, 32) >> shamt
        elif opcode == 0x33 and funct7 == 0x01:  # RV32M
            mnemonic = ["MUL", "MULH", "MULHSU", "MULHU", "DIV", "DIVU", "REM", "REMU"][funct3]
            result = self.m_op(funct3, val1, val2)
        elif opcode == 0x33:  # OP
            mnemonic = {0: "ADD/SUB", 1: "SLL", 2: "SLT", 3: "SLTU",
                        4: "XOR", 5: "SRL/SRA", 6: "OR", 7: "AND"}.get(funct3, "OP?")
            if funct3 == 0:
                if funct7 == 0:
                    result = val1 + val2
                elif funct7 == 0x20:
                    result = val1 - val2
            elif funct3 == 1:
                result = val1 << (val2 & 0x1F)
            elif funct3 == 2:
                result = 1 if self.sext(val1, 32) < self.sext(val2, 32) else 0
            elif funct3 == 3:
                result = 1 if (val1 & 0xFFFFFFFF) < (val2 & 0xFFFFFFFF) else 0
            elif funct3 == 4:
                result = val1 ^ val2
            elif funct3 == 5:
                if funct7 == 0:
                    result = (val1 & 0xFFFFFFFF) >> (val2 & 0x1F)
                elif funct7 == 0x20:
                    result = self.sext(val1, 32) >> (val2 & 0x1F)
            elif funct3 == 6:
                result = val1 | val2
            elif funct3 == 7:
                result = val1 & val2
        elif opcode == 0x63:  # BRANCH
            mnemonic = {0: "BEQ", 1: "BNE", 4: "BLT", 5: "BGE", 6: "BLTU", 7: "BGEU"}.get(funct3, "B?")
            taken = False
            if funct3 == 0: taken = (val1 == val2)
            elif funct3 == 1: taken = (val1 != val2)
            elif funct3 == 4: taken = (self.sext(val1, 32) < self.sext(val2, 32))
            elif funct3 == 5: taken = (self.sext(val1, 32) >= self.sext(val2, 32))
            elif funct3 == 6: taken = ((val1 & 0xFFFFFFFF) < (val2 & 0xFFFFFFFF))
            elif funct3 == 7: taken = ((val1 & 0xFFFFFFFF) >= (val2 & 0xFFFFFFFF))
            if taken:
                next_pc = pc + imm_b
            rd = 0
        elif opcode == 0x0F and funct3 == 0:  # FENCE: no architectural effect
            mnemonic = "FENCE"
            rd = 0

        elif opcode == 0x6F:  # JAL
            mnemonic = "JAL"
            result = pc + 4
            next_pc = pc + imm_j

        result_32 = result & 0xFFFFFFFF
        self.write_reg(rd, result_32)

        entry = {
            "pc": pc, "inst": inst, "mnemonic": mnemonic,
            "rs1": rs1, "rs2": rs2, "rd": rd,
            "val1": val1, "val2": val2,
            "result": result_32, "next_pc": next_pc & 0xFFFFFFFF,
            "taken": taken,
        }
        self.history.append(entry)

        # One-line-per-instruction trace. Grep for "GOLDEN:" to follow the
        # architectural sequence exactly as the golden model sees it.
        if taken is None:
            print(f"GOLDEN: pc={pc:08x} inst={inst:08x} {mnemonic:8s} "
                  f"rs1=x{rs1:<2d}(v={val1:08x}) rs2=x{rs2:<2d}(v={val2:08x}) "
                  f"-> rd=x{rd:<2d} result={result_32:08x} next_pc={entry['next_pc']:08x}")
        else:
            print(f"GOLDEN: pc={pc:08x} inst={inst:08x} {mnemonic:8s} "
                  f"rs1=x{rs1:<2d}(v={val1:08x}) rs2=x{rs2:<2d}(v={val2:08x}) "
                  f"taken={taken} next_pc={entry['next_pc']:08x}")

        self.pc = next_pc & 0xFFFFFFFF
        return rd, result_32

    def dump_history(self, n=25, header="GOLDEN HISTORY (most recent last)"):
        print(f"===== {header} =====")
        for e in list(self.history)[-n:]:
            if e["taken"] is None:
                print(f"  pc={e['pc']:08x} inst={e['inst']:08x} {e['mnemonic']:8s} "
                      f"rs1=x{e['rs1']:<2d}(v={e['val1']:08x}) rs2=x{e['rs2']:<2d}(v={e['val2']:08x}) "
                      f"-> rd=x{e['rd']:<2d} result={e['result']:08x} next_pc={e['next_pc']:08x}")
            else:
                print(f"  pc={e['pc']:08x} inst={e['inst']:08x} {e['mnemonic']:8s} "
                      f"rs1=x{e['rs1']:<2d}(v={e['val1']:08x}) rs2=x{e['rs2']:<2d}(v={e['val2']:08x}) "
                      f"taken={e['taken']} next_pc={e['next_pc']:08x}")
        print("===== END GOLDEN HISTORY =====")


class RandomInstGen:
    def __init__(self, allow_branches=True, seed=None):
        self.model = RV32_GoldenModel()
        self.memory = {}  # PC -> instruction
        self.random = random.Random(seed)
        self.allow_branches = allow_branches

    def generate_inst(self, pc):
        if self.allow_branches:
            inst_types = ["OP-IMM", "OP", "BRANCH"]
        else:
            inst_types = ["OP-IMM", "OP"]
        itype = self.random.choice(inst_types)

        rd = self.random.randint(0, 31)
        rs1 = self.random.randint(0, 31)
        rs2 = self.random.randint(0, 31)
        imm = self.random.randint(0, 0xFFF)

        inst = 0
        if itype == "OP-IMM":
            funct3 = self.random.choice([0, 2, 3, 4, 6, 7, 1, 5])
            if funct3 in [1, 5]:
                imm = imm & 0x1F
                if funct3 == 5:
                    imm = imm | self.random.choice([0, 0x400])
            inst = (imm << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x13
        elif itype == "OP":
            funct3 = self.random.randint(0, 7)
            funct7 = 0
            if funct3 in [0, 5]:
                funct7 = self.random.choice([0, 0x20])
            inst = (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | 0x33
        elif itype == "BRANCH":
            funct3 = self.random.choice([0, 1, 4, 5, 6, 7])
            b_imm = self.random.randint(-20, 20) * 4
            imm_12 = (b_imm >> 12) & 1
            imm_11 = (b_imm >> 11) & 1
            imm_10_5 = (b_imm >> 5) & 0x3F
            imm_4_1 = (b_imm >> 1) & 0xF
            inst = (imm_12 << 31) | (imm_10_5 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (imm_4_1 << 8) | (imm_11 << 7) | 0x63
        elif itype == "JAL":
            j_imm = self.random.randint(-20, 20) * 4
            imm_20 = (j_imm >> 20) & 1
            imm_19_12 = (j_imm >> 12) & 0xFF
            imm_11 = (j_imm >> 11) & 1
            imm_10_1 = (j_imm >> 1) & 0x3FF
            inst = (imm_20 << 31) | (imm_10_1 << 21) | (imm_11 << 20) | (imm_19_12 << 12) | (rd << 7) | 0x6F

        # Log at generation time so you can see the static program layout
        # (PC -> instruction) independent of the dynamic execution trace above.
        print(f"GOLDEN GEN: pc={pc:08x} {itype:8s} inst={inst:08x}")
        return inst

    def get_instruction(self, pc):
        if pc not in self.memory:
            self.memory[pc] = self.generate_inst(pc)
        return self.memory[pc]