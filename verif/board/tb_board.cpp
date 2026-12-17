// Board-like Verilator harness: the core as it is in the Vivado design, without the RVFI tap.
//
//   VChrisPU <image.bin> [max_cycles]
//
// DDR is a flat memory from CORE_BASE up to the end of the frame buffer; the image is loaded at CORE_BASE, where the
// core starts. Both AXI ports are served here. The I port is a read slave with a fixed latency per burst. The D port
// serves reads, writes and the I/O registers of software/common/boardmap.h (buttons and switches from the environment,
// LEDs recorded). The console ring in the mailbox is printed. The frame buffer is shown the way indexed_scaler does it (palette, integer scale, centered) and written as a PPM when the LED
// register reaches a frame number listed in BOARD_SNAP (comma separated) and when the run ends.
//
// Environment: BOARD_I_LAT, BOARD_D_LAT (cycles to the first beat, default 20), BOARD_W_LAT (write response delay, default = D_LAT), BOARD_BTN, BOARD_SW (input values),
//              BOARD_SNAP (frames to dump), BOARD_OUT (file name prefix, default "frame")
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "VChrisPU.h"
#include "verilated.h"
#include "../../software/common/boardmap.h"

static uint64_t g_cycle = 0;   // for the LED log
static const uint32_t DDR_END = FB_BASE + FB_BYTES;

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s image.bin [max_cycles]\n", argv[0]); return 2; }
    const uint64_t max_cycles = argc > 2 ? strtoull(argv[2], nullptr, 0) : 100000000ULL;
    uint32_t jit_state = 0; long jit = 0;   // BOARD_JIT=seed: random backpressure, random latencies, reads returned out of order
    auto rnd = [&]() { jit_state ^= jit_state << 13; jit_state ^= jit_state >> 17; jit_state ^= jit_state << 5; return jit_state; };
    auto env_int = [](const char *n, long d) { return getenv(n) ? strtol(getenv(n), nullptr, 0) : d; };
    const int i_lat = env_int("BOARD_I_LAT", 20), d_lat = env_int("BOARD_D_LAT", 20), w_lat = env_int("BOARD_W_LAT", d_lat);
    jit = env_int("BOARD_JIT", 0); jit_state = jit ? (uint32_t)jit * 2654435761u | 1 : 0;
    const uint32_t btn = env_int("BOARD_BTN", 0), sw = env_int("BOARD_SW", 0);
    std::string out_prefix = getenv("BOARD_OUT") ? getenv("BOARD_OUT") : "frame";
    std::vector<uint32_t> snaps;
    if (const char *s = getenv("BOARD_SNAP")) for (const char *p = s; *p;) { snaps.push_back(strtoul(p, (char **)&p, 0)); if (*p == ',') p++; }

    std::vector<uint32_t> ddr((DDR_END - CORE_BASE) / 4, 0);
    {
        FILE *f = fopen(argv[1], "rb");
        if (!f) { perror(argv[1]); return 2; }
        size_t n = fread(ddr.data(), 1, (DDR_END - CORE_BASE), f);
        fclose(f);
        printf("loaded %zu bytes at %#x\n", n, CORE_BASE);
    }
    auto in_ddr = [&](uint32_t a) { return a >= CORE_BASE && a < DDR_END; };
    auto rd32 = [&](uint32_t a) -> uint32_t { return in_ddr(a) ? ddr[(a - CORE_BASE) >> 2] : 0; };
    auto wr32 = [&](uint32_t a, uint32_t v) { if (in_ddr(a)) ddr[(a - CORE_BASE) >> 2] = v; };
    auto rd64 = [&](uint32_t a) -> uint64_t { a &= ~7u; return ((uint64_t)rd32(a + 4) << 32) | rd32(a); };

    // indexed_scaler: registers as the RTL has them (reset values: 320x200, 2x, enabled). Word index = offset / 4
    std::vector<uint32_t> sc(1024, 0);
    sc[0x100] = 1; sc[0x101] = 320; sc[0x102] = 200; sc[0x103] = 2;

    // What the display shows: the indexed frame buffer through the palette, scaled, centered, black around it
    auto dump_ppm = [&](const std::string &name) {
        FILE *f = fopen(name.c_str(), "wb");
        if (!f) return;
        fprintf(f, "P6\n%d %d\n255\n", DISP_WIDTH, DISP_HEIGHT);
        int sw = sc[0x101], sh = sc[0x102], s = sc[0x103];
        bool show = (sc[0x100] & 1) && s >= 1 && s <= 4 && sw > 0 && sh > 0 && sw <= 1024 && sw * s <= DISP_WIDTH && sh * s <= DISP_HEIGHT;
        int x0 = (DISP_WIDTH - sw * s) / 2, y0 = (DISP_HEIGHT - sh * s) / 2;
        for (int y = 0; y < DISP_HEIGHT; y++)
            for (int x = 0; x < DISP_WIDTH; x++) {
                uint32_t p = 0;
                if (show && x >= x0 && x < x0 + sw * s && y >= y0 && y < y0 + sh * s) {
                    uint32_t a = FB_BASE + ((y - y0) / s) * FB_STRIDE + (x - x0) / s;
                    p = sc[(rd32(a & ~3u) >> (8 * (a & 3))) & 0xff] & 0xffffff;
                }
                fputc((p >> 16) & 0xff, f); fputc((p >> 8) & 0xff, f); fputc(p & 0xff, f);
            }
        fclose(f);
    };

    Verilated::commandArgs(argc, argv);
    Verilated::fatalOnError(false);
    VChrisPU *top = new VChrisPU;
    top->clk = 0; top->rst = 1; top->en = 0;

    // ---- I port: read bursts, one at a time ----
    enum { I_IDLE, I_WAIT, I_DATA } ist = I_IDLE;
    uint32_t i_addr = 0; int i_len = 0, i_beat = 0, i_wait = 0;
    uint64_t i_bursts = 0;
    top->m_axi_i_arready = 1; top->m_axi_i_rvalid = 0; top->m_axi_i_rdata = 0; top->m_axi_i_rlast = 0; top->m_axi_i_rresp = 0;
    bool i_ar_fire = false, i_r_fire = false;
    auto i_sample = [&]() {          // before the clock edge: only look at what the core presents
        i_ar_fire = top->m_axi_i_arvalid && top->m_axi_i_arready;
        i_r_fire  = top->m_axi_i_rvalid && top->m_axi_i_rready;
        if (i_ar_fire) { i_addr = top->m_axi_i_araddr; i_len = top->m_axi_i_arlen + 1; i_bursts++; }
    };
    auto i_drive = [&]() {           // after the clock edge: what the slave presents next
        if (i_ar_fire) { i_beat = 0; i_wait = i_lat; ist = I_WAIT; top->m_axi_i_arready = 0; }
        if (i_r_fire) {
            top->m_axi_i_rvalid = 0;
            if (i_beat == i_len) { ist = I_IDLE; top->m_axi_i_arready = 1; }
        }
        if (ist == I_WAIT) { if (i_wait-- <= 0) ist = I_DATA; }
        if (ist == I_DATA && !top->m_axi_i_rvalid && i_beat < i_len) {
            top->m_axi_i_rdata = rd64(i_addr + 8 * i_beat);
            top->m_axi_i_rlast = (i_beat == i_len - 1);
            top->m_axi_i_rvalid = 1;
            i_beat++;
        }
    };

    // ---- D port: reads (up to 8 queued, answered in order), writes (address + data, then a response) ----
    struct Rd { uint32_t id, addr; int wait; };
    std::vector<Rd> rq;
    bool aw_have = false, w_have = false; uint32_t aw_id = 0, aw_addr = 0; uint64_t w_data = 0; uint8_t w_strb = 0; int w_wait = 0;
    uint64_t d_reads = 0, d_writes = 0, led_writes = 0;
    uint32_t led = 0;
    top->m_axi_d_arready = 1; top->m_axi_d_rvalid = 0; top->m_axi_d_rlast = 1; top->m_axi_d_rresp = 0;
    top->m_axi_d_awready = 1; top->m_axi_d_wready = 1; top->m_axi_d_bvalid = 0; top->m_axi_d_bresp = 0;

    auto io_read = [&](uint32_t a) -> uint32_t {
        if (a == GPIO_IN_BASE)     return btn;
        if (a == GPIO_IN_BASE + 8) return sw;
        if (a == GPIO_LED_BASE)    return led;
        if (a >= SCALER_BASE && a < SCALER_BASE + 0x1000) return a - SCALER_BASE >= 0x400 && a - SCALER_BASE != 0x410 ? sc[(a - SCALER_BASE) >> 2] : 0;
        return 0;
    };
    bool d_ar_fire = false, d_r_fire = false, d_aw_fire = false, d_w_fire = false, d_b_fire = false;
    Rd ar_req{0, 0, 0}; uint32_t aw_id_s = 0, aw_addr_s = 0; uint64_t w_data_s = 0; uint8_t w_strb_s = 0;
    auto d_sample = [&]() {          // before the clock edge
        d_ar_fire = top->m_axi_d_arvalid && top->m_axi_d_arready;
        d_r_fire  = top->m_axi_d_rvalid && top->m_axi_d_rready;
        d_aw_fire = top->m_axi_d_awvalid && top->m_axi_d_awready;
        d_w_fire  = top->m_axi_d_wvalid && top->m_axi_d_wready;
        d_b_fire  = top->m_axi_d_bvalid && top->m_axi_d_bready;
        if (d_ar_fire) { if (top->m_axi_d_arlen != 0) fprintf(stderr, "warning: D read burst of %d beats\n", top->m_axi_d_arlen + 1);
                         ar_req = {top->m_axi_d_arid, top->m_axi_d_araddr, (int)(d_lat + (jit ? rnd() % (d_lat + 1) : 0))}; }
        if (d_aw_fire) { aw_id_s = top->m_axi_d_awid; aw_addr_s = top->m_axi_d_awaddr; }
        if (d_w_fire)  { w_data_s = top->m_axi_d_wdata; w_strb_s = top->m_axi_d_wstrb; }
    };
    std::vector<uint32_t> frames_seen;
    auto d_drive = [&]() {           // after the clock edge
        if (d_ar_fire) { rq.push_back(ar_req); d_reads++; }
        if (d_r_fire) top->m_axi_d_rvalid = 0;
        if (d_aw_fire) { aw_have = true; aw_id = aw_id_s; aw_addr = aw_addr_s; }
        if (d_w_fire)  { w_have = true; w_data = w_data_s; w_strb = w_strb_s; }
        if (d_b_fire) top->m_axi_d_bvalid = 0;
        for (auto &q : rq) if (q.wait > 0) q.wait--;
        top->m_axi_d_arready = rq.size() < 8 && (!jit || rnd() % 3);
        int pick = -1;
        for (size_t k = 0; k < rq.size(); k++) if (rq[k].wait == 0 && (pick < 0 || (jit && rnd() % 2))) pick = (int)k;
        if (!top->m_axi_d_rvalid && pick >= 0 && (!jit || rnd() % 3)) {
            Rd q = rq[pick]; rq.erase(rq.begin() + pick);
            uint64_t d;
            if (q.addr >= 0x40000000u) { uint32_t v = io_read(q.addr & ~3u); d = (uint64_t)v << (32 * ((q.addr >> 2) & 1)); }
            else d = rd64(q.addr);
            top->m_axi_d_rid = q.id; top->m_axi_d_rdata = d; top->m_axi_d_rlast = 1; top->m_axi_d_rresp = 0; top->m_axi_d_rvalid = 1;
        }
        top->m_axi_d_awready = !aw_have && !top->m_axi_d_bvalid && (!jit || rnd() % 3);
        top->m_axi_d_wready  = !w_have  && !top->m_axi_d_bvalid && (!jit || rnd() % 3);
        if (aw_have && w_have && !top->m_axi_d_bvalid) {
            if (jit && rnd() % 3 == 0) {}
            else if (w_wait < w_lat) w_wait++;
            else {
                uint32_t base = aw_addr & ~7u;
                for (int b = 0; b < 8; b++) {
                    if (!((w_strb >> b) & 1)) continue;
                    uint32_t a = base + b;
                    uint8_t v = (w_data >> (8 * b)) & 0xff;
                    if (a >= 0x40000000u) {
                        if ((a & ~3u) == GPIO_LED_BASE) {
                            led = (led & ~(0xffu << (8 * (a & 3)))) | ((uint32_t)v << (8 * (a & 3)));
                        } else if (a >= SCALER_BASE && a < SCALER_BASE + 0x1000) {
                            uint32_t &w = sc[(a - SCALER_BASE) >> 2];
                            w = (w & ~(0xffu << (8 * (a & 3)))) | ((uint32_t)v << (8 * (a & 3)));
                        }
                    } else if (in_ddr(a)) {
                        uint32_t w = rd32(a & ~3u); int sh = 8 * (a & 3);
                        wr32(a & ~3u, (w & ~(0xffu << sh)) | ((uint32_t)v << sh));
                    }
                }
                if ((aw_addr & ~3u) == GPIO_LED_BASE) {
                    led_writes++;
                    if (getenv("BOARD_LEDLOG")) printf("led<-%02x @%llu\n", led & 0xff, (unsigned long long)g_cycle);
                    for (uint32_t s : snaps) if (s == (led & 0xff)) dump_ppm(out_prefix + "_" + std::to_string(s) + ".ppm"), printf("frame %u written\n", s);
                }
                top->m_axi_d_bvalid = 1; top->m_axi_d_bid = aw_id; top->m_axi_d_bresp = 0;
                aw_have = w_have = false; w_wait = 0; d_writes++;
            }
        }
    };

    // Console: print what the core has put in the ring and give the space back
    auto drain_console = [&]() {
        uint32_t head = rd32(MBOX_BASE), tail = rd32(MBOX_BASE + 4);
        if (head == tail) return;
        for (; tail != head; tail++) putchar((rd32(MBOX_BASE + 8 + ((tail % (MBOX_SIZE - 8)) & ~3u)) >> (8 * (tail & 3))) & 0xff);
        wr32(MBOX_BASE + 4, tail);
        fflush(stdout);
    };

    top->eval();
    for (int i = 0; i < 4; i++) {
        top->clk = 0; top->eval(); i_sample(); d_sample();
        top->clk = 1; top->eval(); i_drive(); d_drive();
        if (i == 2) top->rst = 0;
    }
    top->en = 1;

    uint64_t cycle = 0;
    const char *status = "timeout";
    for (; cycle < max_cycles; cycle++) {
        g_cycle = cycle;
        top->clk = 0; top->eval();
        if (top->done_flag) { status = top->illegal_flag ? "illegal" : "done"; break; }
        if (top->ic_error || top->dc_error) { status = "axi_error"; break; }
        i_sample(); d_sample();
        top->clk = 1; top->eval();
        i_drive(); d_drive();
        if ((cycle & 0x3ff) == 0) drain_console();
        if ((cycle & 0xfffff) == 0) { printf("[cycle %llu M, led=%u]\n", (unsigned long long)(cycle >> 20), led & 0xff); fflush(stdout); }
    }
    drain_console();
    printf("\nend status=%s cycles=%llu led=%u icache_bursts=%llu data_reads=%llu data_writes=%llu\n", status,
           (unsigned long long)cycle, led & 0xff, (unsigned long long)i_bursts, (unsigned long long)d_reads, (unsigned long long)d_writes);
    dump_ppm(out_prefix + "_final.ppm");
    top->final();
    delete top;
    return 0;
}
