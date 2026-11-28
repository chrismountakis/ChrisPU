// Verilator harness for ChrisPU: runs one flat binary and logs every RVFI retire.
//
//   ./VChrisPU <test.bin> <retire.log> [max_cycles] [base]
//   base = address the image is linked at (default 0); must equal the build's CHRISPU_ENTRY
//
// Instruction memory model = the one in tb/test_isa.py: the BRAM returns the 64-bit packet
// {mem[a+4], mem[a]} one clock after the address. RVFI is sampled just before each rising
// edge, which is when the ROB consumes its commit.
//
// Log line per retired instruction (all hex):
//   order pc insn rs1 rs1_val rs2 rs2_val rd rd_val next_pc mem_addr rmask wmask mem_rdata mem_wdata
// Last line:  # end status=<done|illegal|timeout> cycles=<n> retired=<n>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include <unordered_map>
#include <unistd.h>

#include "VChrisPU.h"
#include "verilated.h"
#include "verilated_cov.h"

// Read `width` bits starting at `lsb` from a Verilator signal (plain integer or wide array).
template <typename T>
static uint64_t bits(const T &v, int lsb, int width) {
    uint64_t r = ((uint64_t)v >> lsb);
    return width >= 64 ? r : (r & ((1ULL << width) - 1));
}
template <std::size_t N>
static uint64_t bits(const VlWide<N> &v, int lsb, int width) {
    uint64_t r = 0;
    for (int i = 0; i < width; i++) {
        int b = lsb + i;
        if ((v.m_storage[b / 32] >> (b % 32)) & 1) r |= (1ULL << i);
    }
    return r;
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s test.bin retire.log [max_cycles]\n", argv[0]);
        return 2;
    }
    const uint64_t max_cycles = argc > 3 ? strtoull(argv[3], nullptr, 0) : 200000;
    const uint32_t base       = argc > 4 ? (uint32_t)strtoull(argv[4], nullptr, 0) : 0;

    // Flat image at address 0, zero beyond (zero word = halt)
    std::vector<uint32_t> mem;
    {
        FILE *f = fopen(argv[1], "rb");
        if (!f) { perror(argv[1]); return 2; }
        uint8_t b[4];
        size_t n;
        while ((n = fread(b, 1, 4, f)) > 0) {
            for (size_t i = n; i < 4; i++) b[i] = 0;
            mem.push_back(b[0] | (b[1] << 8) | (b[2] << 16) | ((uint32_t)b[3] << 24));
        }
        fclose(f);
    }
    auto word = [&](uint32_t addr) -> uint32_t {
        if (addr < base) return 0;
        uint32_t i = (addr - base) >> 2;
        return i < mem.size() ? mem[i] : 0;
    };

    FILE *log = fopen(argv[2], "w");
    if (!log) { perror(argv[2]); return 2; }

    // The D-cache stand-in holds the program image (data section): hand it over as a hex file
    // (word i of the image is word i of the 16 KB data memory, base is a multiple of 16 KB)
    char dmem_path[128];
    snprintf(dmem_path, sizeof dmem_path, "/tmp/chrispu_dmem_%d.hex", (int)getpid());
    {
        FILE *h = fopen(dmem_path, "w");
        if (!h) { perror(dmem_path); return 2; }
        for (size_t i = 0; i < mem.size(); i++) fprintf(h, "%08x\n", mem[i]);
        fclose(h);
    }
    std::string dmem_arg = std::string("+dmem=") + dmem_path;
    std::vector<const char *> vargs(argv, argv + argc);
    vargs.push_back(dmem_arg.c_str());
    Verilated::commandArgs((int)vargs.size(), vargs.data());
    Verilated::fatalOnError(false);   // a failed SVA assertion is reported, not abort()
    VChrisPU *top = new VChrisPU;

    top->clk = 0; top->rst = 1; top->en = 0;

    // One memory behind both AXI ports: the program image, and the words that stores have changed
    std::unordered_map<uint32_t, uint32_t> stored;
    auto rd32 = [&](uint32_t a) -> uint32_t {
        auto it = stored.find(a >> 2);
        return it != stored.end() ? it->second : word(a & ~3u);
    };
    auto wr8 = [&](uint32_t a, uint8_t v) {
        uint32_t w = rd32(a);
        int sh = 8 * (a & 3);
        stored[a >> 2] = (w & ~(0xffu << sh)) | ((uint32_t)v << sh);
    };
    auto rd64 = [&](uint32_t a) -> uint64_t { a &= ~7u; return ((uint64_t)rd32(a + 4) << 32) | rd32(a); };

    // Instruction memory behind the AXI3 read port of the core: one burst at a time, ic_lat cycles from the address to
    // the first beat, a random arready and random gaps between beats (percent per cycle), like the slave model
    // of the cache tests. The program is the flat image
    const int ic_lat     = getenv("CHRISPU_IC_LAT")     ? atoi(getenv("CHRISPU_IC_LAT"))     : 20;
    const int gap_pct    = getenv("CHRISPU_IC_GAP")     ? atoi(getenv("CHRISPU_IC_GAP"))     : 25;
    const int arrdy_pct  = getenv("CHRISPU_IC_ARREADY") ? atoi(getenv("CHRISPU_IC_ARREADY")) : 50;
    srand(getenv("CHRISPU_IC_SEED") ? atoi(getenv("CHRISPU_IC_SEED")) : 1);
    enum { AX_IDLE, AX_WAIT, AX_DATA } ax = AX_IDLE;
    uint32_t ax_base = 0;
    int ax_len = 0, ax_beat = 0, ax_wait = 0;
    bool beat_taken = false;
    uint64_t ic_misses = 0;
    top->m_axi_i_arready = 0; top->m_axi_i_rvalid = 0; top->m_axi_i_rdata = 0; top->m_axi_i_rlast = 0; top->m_axi_i_rresp = 0;
    auto axi_sample = [&]() {        // before the clock edge: what the core presents this cycle
        if (ax == AX_IDLE && top->m_axi_i_arvalid && top->m_axi_i_arready) {
            ax_base = top->m_axi_i_araddr; ax_len = top->m_axi_i_arlen + 1; ax_beat = 0; ax_wait = ic_lat; ax = AX_WAIT; ic_misses++;
        }
        if (top->m_axi_i_rvalid && top->m_axi_i_rready) beat_taken = true;
    };
    auto axi_drive = [&]() {         // after the clock edge: what the slave presents next cycle
        top->m_axi_i_arready = (ax == AX_IDLE) && (rand() % 100 < arrdy_pct);
        if (ax == AX_WAIT) { if (ax_wait == 0) ax = AX_DATA; else ax_wait--; }
        if (ax == AX_DATA) {
            if (beat_taken) {
                top->m_axi_i_rvalid = 0; beat_taken = false;
                if (ax_beat == ax_len) ax = AX_IDLE;
            }
            if (ax == AX_DATA && !top->m_axi_i_rvalid && ax_beat < ax_len && rand() % 100 >= gap_pct) {
                uint32_t a = ax_base + 8 * ax_beat;
                top->m_axi_i_rdata  = rd64(a);
                top->m_axi_i_rlast  = (ax_beat == ax_len - 1);
                top->m_axi_i_rresp  = 0;
                top->m_axi_i_rvalid = 1;
                ax_beat++;
            }
        }
    };

    // Data side, AXI3 read and write slave on the same memory. Up to four reads are held and answered in a random
    // order, a write needs its address and its data and is answered after a delay. Percent per cycle, like above
    const int d_lat     = getenv("CHRISPU_D_LAT")     ? atoi(getenv("CHRISPU_D_LAT"))     : 20;
    const int d_gap     = getenv("CHRISPU_D_GAP")     ? atoi(getenv("CHRISPU_D_GAP"))     : 25;
    const int d_arrdy   = getenv("CHRISPU_D_ARREADY") ? atoi(getenv("CHRISPU_D_ARREADY")) : 50;
    struct RdSlot { bool used = false; uint32_t id = 0, addr = 0; int wait = 0; } rq[4];
    bool d_beat_taken = false, aw_have = false, w_have = false, b_taken = false;
    uint32_t aw_id = 0, aw_addr = 0;
    uint64_t w_data = 0;
    uint8_t  w_strb = 0;
    int w_wait = 0;
    uint64_t d_reads = 0, d_writes = 0;
    top->m_axi_d_arready = 0; top->m_axi_d_rvalid = 0; top->m_axi_d_rdata = 0; top->m_axi_d_rlast = 0; top->m_axi_d_rresp = 0; top->m_axi_d_rid = 0;
    top->m_axi_d_awready = 0; top->m_axi_d_wready = 0; top->m_axi_d_bvalid = 0; top->m_axi_d_bresp = 0; top->m_axi_d_bid = 0;
    auto dmem_sample = [&]() {       // before the clock edge
        if (top->m_axi_d_arvalid && top->m_axi_d_arready) {
            for (auto &q : rq) if (!q.used) { q.used = true; q.id = top->m_axi_d_arid; q.addr = top->m_axi_d_araddr; q.wait = d_lat; d_reads++; break; }
        }
        if (top->m_axi_d_rvalid && top->m_axi_d_rready) d_beat_taken = true;
        if (top->m_axi_d_awvalid && top->m_axi_d_awready) { aw_have = true; aw_id = top->m_axi_d_awid; aw_addr = top->m_axi_d_awaddr; }
        if (top->m_axi_d_wvalid && top->m_axi_d_wready)   { w_have = true; w_data = top->m_axi_d_wdata; w_strb = top->m_axi_d_wstrb; }
        if (top->m_axi_d_bvalid && top->m_axi_d_bready) b_taken = true;
    };
    auto dmem_drive = [&]() {        // after the clock edge
        bool free_slot = false;
        for (auto &q : rq) { if (!q.used) free_slot = true; else if (q.wait > 0) q.wait--; }
        top->m_axi_d_arready = free_slot && (rand() % 100 < d_arrdy);
        if (d_beat_taken) { top->m_axi_d_rvalid = 0; d_beat_taken = false; }
        if (!top->m_axi_d_rvalid && rand() % 100 >= d_gap) {
            int pick = -1, cnt = 0;
            for (int i = 0; i < 4; i++) if (rq[i].used && rq[i].wait == 0) { cnt++; if (rand() % cnt == 0) pick = i; }
            if (pick >= 0) {
                top->m_axi_d_rid = rq[pick].id; top->m_axi_d_rdata = rd64(rq[pick].addr);
                top->m_axi_d_rresp = 0; top->m_axi_d_rlast = 1; top->m_axi_d_rvalid = 1;
                rq[pick].used = false;
            }
        }
        top->m_axi_d_awready = !aw_have && !top->m_axi_d_bvalid && (rand() % 100 < d_arrdy);
        top->m_axi_d_wready  = !w_have  && !top->m_axi_d_bvalid && (rand() % 100 < d_arrdy);
        if (b_taken) { top->m_axi_d_bvalid = 0; b_taken = false; }
        if (aw_have && w_have && !top->m_axi_d_bvalid) {
            if (w_wait < d_lat) w_wait++;
            else if (rand() % 100 >= d_gap) {
                for (int b = 0; b < 8; b++) if ((w_strb >> b) & 1) wr8((aw_addr & ~7u) + b, (w_data >> (8 * b)) & 0xff);
                top->m_axi_d_bvalid = 1; top->m_axi_d_bid = aw_id; top->m_axi_d_bresp = 0;
                aw_have = w_have = false; w_wait = 0; d_writes++;
            }
        }
    };
    top->eval();

    uint64_t retired = 0, cycle = 0;
    int drain = 0;
    const char *status = "timeout";
    // Ported from the old cocotb testbench: stuck detection and "nothing commits after halt"
    const uint64_t STUCK_CYCLES = 1000;     // no retire for this long, while not halted, is a deadlock
    uint64_t last_retire_cycle = 0, done_cycle = 0, retired_at_done = 0, late_commits = 0;
    bool halted = false;

    // 3 reset cycles, 1 idle cycle, then enable (same as the cocotb tests)
    for (int i = 0; i < 4; i++) {
        top->clk = 0; top->eval();
        axi_sample(); dmem_sample();
        top->clk = 1; top->eval();
        axi_drive(); dmem_drive();
        if (i == 2) top->rst = 0;
    }
    top->en = 1;

    for (cycle = 0; cycle < max_cycles; cycle++) {
        top->clk = 0;
        top->eval();

        // RVFI as seen by the edge that is about to happen
        for (int w = 0; w < 2; w++) {
            if (!((top->rvfi_valid >> w) & 1)) continue;
            fprintf(log, "%llx %x %08x %x %x %x %x %x %x %x %x %x %x %x %x %llx\n",
                    (unsigned long long)bits(top->rvfi_order, w * 64, 64),
                    (unsigned)bits(top->rvfi_pc_rdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_insn, w * 32, 32),
                    (unsigned)bits(top->rvfi_rs1_addr, w * 5, 5),
                    (unsigned)bits(top->rvfi_rs1_rdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_rs2_addr, w * 5, 5),
                    (unsigned)bits(top->rvfi_rs2_rdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_rd_addr, w * 5, 5),
                    (unsigned)bits(top->rvfi_rd_wdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_pc_wdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_mem_addr, w * 32, 32),
                    (unsigned)bits(top->rvfi_mem_rmask, w * 4, 4),
                    (unsigned)bits(top->rvfi_mem_wmask, w * 4, 4),
                    (unsigned)bits(top->rvfi_mem_rdata, w * 32, 32),
                    (unsigned)bits(top->rvfi_mem_wdata, w * 32, 32),
                    (unsigned long long)cycle);
            retired++;
            last_retire_cycle = cycle;
        }

        if (Verilated::threadContextp()->gotError()) {   // SVA assertion failed (message already printed)
            status = "assert";
            break;
        }
        if (top->done_flag) {
            status = top->illegal_flag ? "illegal" : "done";
            if (!halted) { halted = true; done_cycle = cycle; retired_at_done = retired; }
            else late_commits = retired - retired_at_done;
            if (++drain > 50) break;     // keep clocking: end-of-program assertions, late commits
        } else if (cycle - last_retire_cycle > STUCK_CYCLES) {
            status = "stuck";
            break;
        }

        axi_sample(); dmem_sample();
        top->clk = 1;
        top->eval();
        axi_drive(); dmem_drive();
        if (Verilated::threadContextp()->gotError()) {
            status = "assert";
            break;
        }
    }

    // cycles = cycle the halt flag rose (not counting the drain), so IPC is not diluted by it
    fprintf(log, "# end status=%s cycles=%llu retired=%llu late_commits=%llu\n", status,
            (unsigned long long)(halted ? done_cycle : cycle), (unsigned long long)retired,
            (unsigned long long)late_commits);
    fprintf(log, "# icache refills=%llu data reads=%llu writes=%llu\n", (unsigned long long)ic_misses, (unsigned long long)d_reads, (unsigned long long)d_writes);
    fclose(log);
    unlink(dmem_path);
    top->final();
#if VM_COVERAGE
    if (const char *cov = getenv("CHRISPU_COV"))
        Verilated::threadContextp()->coveragep()->write(cov);
#endif
    delete top;
    return 0;
}
