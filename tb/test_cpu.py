import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from rv32_golden import RandomInstGen

# Opcodes
OP_IMM   = 0x13
OP_ADD   = 0x33
OP_BRANCH = 0x63

def make_inst(opcode, rd, rs1, rs2, imm=0):
    funct3 = 0
    funct7 = 0
    if opcode == OP_IMM:
        return (imm << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode
    elif opcode == OP_ADD:
        return (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode
    return 0


def ext_op(rng):
    # LUI / AUIPC / MUL with random registers and immediates
    rd, rs1, rs2 = rng.randint(0, 31), rng.randint(0, 31), rng.randint(0, 31)
    kind = rng.choice(["LUI", "AUIPC", "MUL"])
    if kind == "LUI":
        return (rng.randint(0, 0xFFFFF) << 12) | (rd << 7) | 0x37
    if kind == "AUIPC":
        return (rng.randint(0, 0xFFFFF) << 12) | (rd << 7) | 0x17
    return (0x01 << 25) | (rs2 << 20) | (rs1 << 15) | (rd << 7) | OP_ADD


def m_op(rng):
    # Any RV32M op (funct3 picks MUL..REMU) with random registers
    rd, rs1, rs2 = rng.randint(0, 31), rng.randint(0, 31), rng.randint(0, 31)
    return (0x01 << 25) | (rs2 << 20) | (rs1 << 15) | (rng.randint(0, 7) << 12) | (rd << 7) | OP_ADD


def fence_op(rng):
    # FENCE rw,rw or FENCE iorw,iorw (rd/rs1 fields left 0)
    return rng.choice([0x0330000F, 0x0FF0000F])


def jal_op(rng):
    # Forward JAL 1..10 instructions ahead, random link register
    rd = rng.randint(0, 31)
    j = rng.randint(1, 10) * 4
    return (((j >> 20) & 1) << 31) | (((j >> 1) & 0x3FF) << 21) | (((j >> 11) & 1) << 20) \
           | (((j >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F


async def run_random_test(dut, name, allow_branches, target_commits, fixed_inst=None, extra_ops=False, jal_rate=0.0, m_rate=0.0, fence_rate=0.0, program=None):
    clock = Clock(dut.clk, 10, units="ns")
    cocotb.start_soon(clock.start())

    dut.rst.value = 1
    dut.en.value = 0
    dut.imem_rdata.value = 0

    gen = RandomInstGen(allow_branches=allow_branches, seed=0)
    if fixed_inst is not None:
        # Every address holds the same instruction
        gen.generate_inst = lambda pc: fixed_inst
    elif program is not None:
        # Directed program from address 0, zeros after it
        gen.generate_inst = lambda pc: program[pc // 4] if pc // 4 < len(program) else 0
    elif extra_ops:
        # Mix LUI/AUIPC/MUL into the normal generator
        base_gen = gen.generate_inst
        gen.generate_inst = lambda pc: ext_op(gen.random) if gen.random.random() < 0.3 else base_gen(pc)
    elif jal_rate > 0:
        # Mix forward JALs into the normal generator
        base_gen = gen.generate_inst
        gen.generate_inst = lambda pc: jal_op(gen.random) if gen.random.random() < jal_rate else base_gen(pc)
    elif fence_rate > 0:
        # Mix FENCEs into the normal generator
        base_gen = gen.generate_inst
        gen.generate_inst = lambda pc: fence_op(gen.random) if gen.random.random() < fence_rate else base_gen(pc)
    elif m_rate > 0:
        # Mix MUL/MULH*/DIV/REM into the normal generator
        base_gen = gen.generate_inst
        gen.generate_inst = lambda pc: m_op(gen.random) if gen.random.random() < m_rate else base_gen(pc)

    async def memory_model():
        while True:
            await RisingEdge(dut.clk)
            try:
                addr = int(dut.imem_addr.value) & 0xFFFFFFFF
                inst0 = gen.get_instruction(addr)
                inst1 = gen.get_instruction((addr + 4) & 0xFFFFFFFF)
                dut.imem_rdata.value = (inst1 << 32) | inst0
            except ValueError:
                dut.imem_rdata.value = 0

    cocotb.start_soon(memory_model())

    # Wait for reset to finish
    await Timer(20, units="ns")
    dut.rst.value = 0
    await RisingEdge(dut.clk)
    dut.en.value = 1

    # Pre-generate some instructions
    for i in range(0, 0x10000, 4):
        gen.get_instruction(i)

    cycle_count = 0
    commits = 0
    last_commit_cycle = 0

    branches_executed = 0
    branches_taken = 0

    while True:
        await RisingEdge(dut.clk)
        cycle_count += 1

        # Trace Output Model
        if dut.dmem_en.value == 1 and dut.dmem_wen.value != 0:
            wdata = int(dut.dmem_wdata.value)
            lane0 = wdata & 0xFFFFFFFF
            lane1 = (wdata >> 32) & 0xFFFFFFFF

            com_valid = 0
            if lane0 != 0: com_valid |= 1
            if lane1 != 0: com_valid |= 2

            lanes_to_check = []
            if (com_valid & 1): lanes_to_check.append(("lane0", lane0))
            if (com_valid & 2): lanes_to_check.append(("lane1", lane1))

            cocotb.log.info(f"[{name}] RAW wdata={wdata:016x} lane0={lane0:08x} lane1={lane1:08x} com_valid={com_valid}")

            for lane_name, lane in lanes_to_check:
                lrd = (lane >> 27) & 0x1F
                res = lane & 0x7FF  # bits [10:0] = result; bit 11 is always-set sentinel, not part of result

                golden_pc = gen.model.pc
                exp_inst = gen.get_instruction(golden_pc)

                if (exp_inst & 0x7F) == 0x63:
                    branches_executed += 1

                exp_rd, exp_res = gen.model.execute_instruction(exp_inst, golden_pc)

                if (exp_inst & 0x7F) == 0x63:
                    if gen.model.pc != golden_pc + 4:
                        branches_taken += 1

                cocotb.log.info(f"[{name}] Commit {commits} ({lane_name}): PC={golden_pc:08x} INST={exp_inst:08x} "
                                 f"RD={exp_rd} RES={exp_res & 0x7FF} | CPU_RD={lrd} CPU_RES={res}")

                if lrd != exp_rd or res != (exp_res & 0x7FF):
                    cocotb.log.error(f"[{name}] MISMATCH at pc {golden_pc:08x} ({lane_name}): "
                                      f"expected rd={exp_rd} res={exp_res & 0x7FF}, got rd={lrd} res={res}")
                    gen.model.dump_history(n=25, header=f"{name} GOLDEN HISTORY LEADING UP TO MISMATCH")

                assert lrd == exp_rd, f"Mismatch RD at pc {golden_pc:08x}: expected {exp_rd}, got {lrd}"
                assert res == (exp_res & 0x7FF), f"Mismatch RES at pc {golden_pc:08x}: expected {exp_res & 0x7FF}, got {res}"

                commits += 1
                last_commit_cycle = cycle_count

        if cycle_count - last_commit_cycle > 1000:
            cocotb.log.error(f"[{name}] CPU STUCK! No commits for 1000 cycles. (Total commits: {commits})")
            gen.model.dump_history(n=25, header=f"{name} GOLDEN HISTORY AT STALL")
            assert False, "Simulation stuck"

        if commits >= target_commits:
            break

    ipc = commits / cycle_count
    cocotb.log.info(f"[{name}] SUCCESS! Verified {commits} instructions in {cycle_count} cycles.")
    cocotb.log.info(f"[{name}] IPC: {ipc:.4f}")
    if allow_branches:
        cocotb.log.info(f"[{name}] Branches Executed: {branches_executed}")
        cocotb.log.info(f"[{name}] Branches Taken: {branches_taken}")

@cocotb.test()
async def test_cpu_integer(dut):
    # Only integer ops, NO branches
    await run_random_test(dut, "test_cpu_integer", allow_branches=False, target_commits=10000)

@cocotb.test()
async def test_cpu_random(dut):
    # Full mix including branches
    await run_random_test(dut, "test_cpu_random", allow_branches=True, target_commits=10000)

@cocotb.test()
async def test_cpu_dep_chain(dut):
    # addi x1, x1, 1 forever: every instr depends on the previous one, so issue
    # runs slower than dispatch and the IQ/ROB fill up -> exercises dispatch stalls
    addi_x1 = (1 << 20) | (1 << 15) | (0 << 12) | (1 << 7) | OP_IMM
    await run_random_test(dut, "test_cpu_dep_chain", allow_branches=False,
                          target_commits=2000, fixed_inst=addi_x1)
@cocotb.test()
async def test_cpu_ext_ops(dut):
    # Random ALU/branch mix plus LUI, AUIPC and MUL
    await run_random_test(dut, "test_cpu_ext_ops", allow_branches=True,
                          target_commits=10000, extra_ops=True)


def addi(rd, rs1, imm):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (rd << 7) | OP_IMM

def bne(rs1, rs2, off):
    b = off & 0x1FFF
    return (((b >> 12) & 1) << 31) | (((b >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) \
           | (1 << 12) | (((b >> 1) & 0xF) << 8) | (((b >> 11) & 1) << 7) | OP_BRANCH

def beq(rs1, rs2, off):
    return bne(rs1, rs2, off) & ~(1 << 12)

def itype(funct3, rd, rs1, imm):
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | OP_IMM

def rtype(funct7, funct3, rd, rs1, rs2):
    return (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | OP_ADD

def lui(rd, imm20):
    return (imm20 << 12) | (rd << 7) | 0x37

def jal(rd, off):
    j = off & 0x1FFFFF
    return (((j >> 20) & 1) << 31) | (((j >> 1) & 0x3FF) << 21) | (((j >> 11) & 1) << 20) \
           | (((j >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F

@cocotb.test()
async def test_cpu_halt(dut):
    # Loop, then the all-zero end marker. done_flag must rise only after the loop has
    # fully committed (1 + 5*3 + 1 = 17 instructions), and nothing may commit after it.
    prog = [addi(2, 0, 5), addi(1, 1, 1), addi(2, 2, -1), bne(2, 0, -8), addi(3, 0, 7), 0]
    expected_commits = 17

    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.rst.value = 1
    dut.en.value = 0
    dut.imem_rdata.value = 0

    def word(addr):
        return prog[addr // 4] if addr // 4 < len(prog) else 0

    async def memory_model():
        while True:
            await RisingEdge(dut.clk)
            addr = int(dut.imem_addr.value) & 0xFFFFFFFF
            dut.imem_rdata.value = (word(addr + 4) << 32) | word(addr)

    cocotb.start_soon(memory_model())

    await Timer(20, units="ns")
    dut.rst.value = 0
    await RisingEdge(dut.clk)
    dut.en.value = 1

    commits = 0
    for _ in range(2000):
        await RisingEdge(dut.clk)
        if int(dut.dmem_en.value) and int(dut.dmem_wen.value):
            wdata = int(dut.dmem_wdata.value)
            commits += ((wdata & 0xFFFFFFFF) != 0) + ((wdata >> 32) != 0)
        if int(dut.done_flag.value):
            break

    assert int(dut.done_flag.value), "done_flag never rose"
    for _ in range(50):
        await RisingEdge(dut.clk)
        assert not (int(dut.dmem_en.value) and int(dut.dmem_wen.value)), "commit after done_flag"

    cocotb.log.info(f"[test_cpu_halt] done after {commits} commits, illegal_flag={int(dut.illegal_flag.value)}")
    assert commits == expected_commits, f"expected {expected_commits} commits before done, got {commits}"
    assert int(dut.illegal_flag.value) == 0, "illegal_flag set for the end marker"
    cocotb.log.info(f"[test_cpu_halt] SUCCESS! done_flag after exactly {commits} commits")

@cocotb.test()
async def test_cpu_mul(dut):
    # No branches, so the program runs straight through and registers fill with
    # real values from ADDI/LUI/AUIPC; the MULs then multiply non-zero operands
    await run_random_test(dut, "test_cpu_mul", allow_branches=False,
                          target_commits=10000, extra_ops=True)


@cocotb.test()
async def test_cpu_jal(dut):
    # Branch mix with ~8% forward JALs: decode redirects, BTB learning, JAL + branch packets
    await run_random_test(dut, "test_cpu_jal", allow_branches=True,
                          target_commits=10000, jal_rate=0.08)


@cocotb.test()
async def test_cpu_muldiv(dut):
    # Straight-line ALU code with ~10% RV32M ops: back-to-back divides and
    # DIV/MUL contention for the shared writeback port
    await run_random_test(dut, "test_cpu_muldiv", allow_branches=False,
                          target_commits=10000, m_rate=0.1)


def div_stress_prog():
    # LCG loop that branches on a pseudo-random bit (gshare cannot learn it):
    #  - the branch waits on a MUL chain, and the loop waits on the previous iteration's
    #    last divide, so a wrong-path DIV finds the divider idle and is killed mid-divide
    #  - two interleaved MUL chains keep WB_MUL busy while a DIVU finishes
    #  - divide by zero and -2^31 / -1 every iteration
    prog = [
        lui(10, 0x41C65),            # x10 = 1103515245 (LCG multiplier)
        addi(10, 10, -403),
        addi(11, 0, 1234),           # x11 = LCG increment
        addi(6, 0, 1),               # x6  = seed
        addi(7, 0, -7),
        lui(13, 0x80000),            # x13 = -2^31
        addi(14, 0, -1),
    ]
    loop = 4 * len(prog)
    prog += [
        rtype(1, 0, 6, 6, 10),       # loop: mul  x6, x6, x10
        rtype(0, 0, 6, 6, 16),       #       add  x6, x6, x16   (last divide of the previous iteration)
        rtype(0, 0, 6, 6, 11),       #       add  x6, x6, x11
        rtype(1, 0, 17, 6, 6),       #       mul  x17, x6, x6
        rtype(1, 0, 17, 17, 6),      #       mul  x17, x17, x6
        itype(5, 3, 17, 16),         #       srli x3, x17, 16
        itype(7, 3, 3, 1),           #       andi x3, x3, 1
        beq(3, 0, 12),               #       beq  x3, x0, skip
        rtype(1, 4, 4, 13, 7),       #       div  x4, x13, x7   (killed when the beq was mispredicted)
        rtype(1, 6, 5, 6, 7),        #       rem  x5, x6, x7
        rtype(1, 5, 8, 6, 7),        # skip: divu x8, x6, x7
    ]
    for _ in range(14):
        prog += [rtype(1, 0, 20, 20, 10), rtype(1, 0, 21, 21, 11)]   # mul x20 / mul x21 chains
    prog += [
        rtype(1, 7, 9, 6, 0),        #       remu x9, x6, x0    (by zero)
        rtype(1, 4, 12, 13, 14),     #       div  x12, x13, x14 (overflow)
        rtype(1, 6, 15, 13, 14),     #       rem  x15, x13, x14 (overflow)
        rtype(1, 4, 16, 6, 0),       #       div  x16, x6, x0   (by zero)
    ]
    prog.append(jal(0, loop - 4 * len(prog)))
    return prog

@cocotb.test()
async def test_cpu_div_stress(dut):
    await run_random_test(dut, "test_cpu_div_stress", allow_branches=True,
                          target_commits=4000, program=div_stress_prog())


@cocotb.test()
async def test_cpu_fence(dut):
    # Branch mix with ~5% FENCEs: decoded and committed as no-ops
    await run_random_test(dut, "test_cpu_fence", allow_branches=True,
                          target_commits=10000, fence_rate=0.05)
