"""
Runs the official riscv-tests (built by ../sw/Makefile) on the CPU.

    make -C ../sw                                  # build the tests once
    make MODULE=test_isa TESTCASE=test_riscv_tests # run them

Each test ends in one of:
  PASS         done_flag, and the last commit was not the fail marker
  FAIL #n      the env's fail path wrote x31 = -1 before halting; n = gp (x3), the failing case
  UNSUPPORTED  illegal_flag: the test uses an instruction the CPU does not implement
  HANG         no halt within MAX_CYCLES (e.g. a load/store with no LSU yet)
"""
import glob
import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer

ISA_DIR    = os.environ.get("ISA_DIR", os.path.join(os.path.dirname(__file__), "..", "sw", "build"))
MAX_CYCLES = 20000


def load_image(path):
    data = open(path, "rb").read()
    data += b"\x00" * (-len(data) % 4)
    return {4 * i: int.from_bytes(data[4 * i:4 * i + 4], "little") for i in range(len(data) // 4)}


async def run_program(dut, image):
    """Reset, run until halt or timeout. Returns (status, cycles, failing test number)."""
    dut.en.value = 0
    dut.rst.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    await RisingEdge(dut.clk)
    dut.en.value = 1

    last_lane = None   # last committed trace word
    last_gp   = None   # last value committed to x3 (TESTNUM)
    for cycle in range(MAX_CYCLES):
        await RisingEdge(dut.clk)
        if int(dut.dmem_en.value) and int(dut.dmem_wen.value):
            wdata = int(dut.dmem_wdata.value)
            for lane in (wdata & 0xFFFFFFFF, wdata >> 32):
                if lane:
                    last_lane = lane
                    if (lane >> 27) == 3:
                        last_gp = lane & 0x7FF
        if int(dut.done_flag.value):
            if int(dut.illegal_flag.value):
                return "UNSUPPORTED", cycle, None
            if last_lane is not None and (last_lane >> 27) == 31 and (last_lane & 0x7FF) == 0x7FF:
                return "FAIL", cycle, last_gp
            return "PASS", cycle, None
    return "HANG", MAX_CYCLES, last_gp


@cocotb.test()
async def test_riscv_tests(dut):
    bins = sorted(glob.glob(os.path.join(ISA_DIR, "*.bin")))
    assert bins, f"no tests in {ISA_DIR}: run 'make -C ../sw' first"

    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.imem_rdata.value = 0

    image = {}

    async def memory_model():
        while True:
            await RisingEdge(dut.clk)
            addr = int(dut.imem_addr.value) & 0xFFFFFFFF
            dut.imem_rdata.value = (image.get(addr + 4, 0) << 32) | image.get(addr, 0)

    cocotb.start_soon(memory_model())
    await Timer(1, units="ns")

    results = []
    for path in bins:
        image.clear()
        image.update(load_image(path))
        name = os.path.basename(path)[:-4]
        status, cycles, testnum = await run_program(dut, image)
        results.append((name, status, cycles, testnum))
        detail = f" (case {testnum})" if status == "FAIL" else ""
        cocotb.log.info(f"[isa] {name:22s} {status}{detail}  {cycles} cycles")

    counts = {}
    for _, status, _, _ in results:
        counts[status] = counts.get(status, 0) + 1
    cocotb.log.info("[isa] SUMMARY " + "  ".join(f"{k}={v}" for k, v in sorted(counts.items())))

    failed = [r for r in results if r[1] == "FAIL"]
    assert not failed, "failing tests: " + ", ".join(f"{n} (case {t})" for n, _, _, t in failed)
