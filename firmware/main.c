// ChrisPU ZedBoard boot firmware, runs on the ARM from the on-chip RAM (the BootROM loads it from BOOT.BIN).
//
// Boot flow (the card is the only thing needed, the Mac is not):
//   1. ps7_init (DDR, clocks, MIO pins), UART, global timer
//   2. mount the SD card, parse boot.cfg                              loader.c
//   3. read the bitstream from the card and program the FPGA          loader.c, platform.c
//   4. load the menu program to the core's memory and start the core  platform.c
//   5. serve the core: forward its console text, and when the menu asks for an entry, load it from the card and
//      restart the core (the launch block in software/common/boardmap.h)
// If the card cannot be booted the firmware falls back to the command loop of the Mac loader (hostcmd.c).
#include <stdint.h>
#include "hw.h"
#include "platform.h"
#include "loader.h"
#include "hostcmd.h"
#include "xil_printf.h"
#include "xtime_l.h"
#include "ps7_init.h"

#define MAGIC 0xC5                       // a command byte from the host (hostcmd.c) takes over from the console loop

static int sd_mode;                      // 1 while running from the card: the console loop also serves launch requests

// ---------------------------------------------------------------------------------------------------------------
// Start an entry (or the menu): the core is in reset while its images are loaded, then the mailboxes, VDMA and HDMI
// are set up and the core is released. A failed entry falls back to the menu with the error in the launch block.
// Returns 0, or -1 if not even the menu could be loaded.
static int launch(uint32_t entry) {
    core_hold();
    int err = LERR_NONE;
    uint32_t started = entry;
    if (entry == LAUNCH_MENU)                       err = loader_load_menu();
    else if (entry < (uint32_t)loader_entry_count()) err = loader_load_entry((int)entry);
    else                                             err = LERR_NOENTRY;

    if (err && entry != LAUNCH_MENU) {
        xil_printf("[fw] launching entry %u failed (error %d), back to the menu\r\n", entry, err);
        started = LAUNCH_MENU;
        if (loader_load_menu()) return -1;
    } else if (err) {
        return -1;
    }

    uint32_t vw, vh;
    loader_entry_video(started == LAUNCH_MENU ? -1 : (int)started, &vw, &vh);   // the menu and a failed entry get the default frame
    plat_prepare(vw, vh);
    loader_publish_table();
    launch_t *L = (launch_t *)LAUNCH_BASE;
    L->status = err ? LAUNCH_ST_ERROR : LAUNCH_ST_IDLE;
    L->err = (unsigned)err;
    L->entry_launched = started;
    core_start();
    xil_printf("[fw] core running, console follows\r\n");
    return 0;
}

// A request from the menu (or from a program that wants to return to it). Returns 1 if one was served, -1 on a fatal error.
static int service_requests(void) {
    launch_t *L = (launch_t *)LAUNCH_BASE;
    if (L->req_seq != L->ack_seq) {
        uint32_t seq = L->req_seq, entry = L->req_entry;
        xil_printf("\r\n[fw] launch request %u: entry %d\r\n", seq, (int)entry);
        if (launch(entry) < 0) return -1;
        L = (launch_t *)LAUNCH_BASE;                // the block was rewritten: the core starts with ack_seq = req_seq = 0
        return 1;
    }
    if (plat_button_pressed()) {
        xil_printf("\r\n[fw] PS button: back to the menu\r\n");
        if (launch(LAUNCH_MENU) < 0) return -1;
        return 1;
    }
    return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// Forward the core's console to the UART, watch its status, serve launch requests.
static void console_loop(void) {
    mbox_t *m = (mbox_t *)MBOX_BASE;
    uint32_t last_status = 0xFFFFFFFF, idle = 0, silent = 0, hdmitick = 0;
    for (;;) {
        // a command byte from the host ends the console: the core goes back into reset and the command loop takes over,
        // the PL stays configured, so the next program can be loaded without sending the bitstream again
        if (plat_rx_ready() && plat_rx_byte() == MAGIC) {
            core_hold();
            sd_mode = 0;
            return;
        }
        uint32_t h = m->head, t = m->tail;
        while (t != h) { plat_putc(m->buf[t % sizeof m->buf]); t++; silent = 0; }
        m->tail = t;

        if (sd_mode && service_requests() < 0) {
            xil_printf("[fw] cannot load the menu, waiting for the host loader\r\n");
            core_hold();
            sd_mode = 0;
            return;
        }

        if (++idle > 100000) {
            idle = 0;
            uint32_t s = plat_core_status();                // low 4 bits {dc_error, ic_error, illegal, done}, the rest is the LSU debug word (cpu.sv)
            if (++hdmitick % 10 == 0) plat_hdmi_check();
            if ((s & 0xF) != (last_status & 0xF)) { last_status = s; xil_printf("\r\n[fw] core status %08x\r\n", s & 0xF); }
            // no console output for a while: show the debug word, twice to see whether it moves (a hung core keeps it)
            ++silent;
            if (silent == 20 || silent == 40) xil_printf("\r\n[fw] core silent, debug %08x\r\n", s);
        }
    }
}

// "start" of the host protocol: the same sequence as a launch, without the card
static void host_start(void) {
    plat_prepare(FB_WIDTH, FB_HEIGHT);
    core_start();
    xil_printf("[fw] core running, console follows\r\n");
    console_loop();
}

// ---------------------------------------------------------------------------------------------------------------
#ifdef SD_SELFTEST
// Self test build: there is no core, so this plays the menu: it asks for an entry and prints a checksum
// of what landed in the core's memory, so the host script can compare it with the file on the card image.
static uint32_t crc_of(uint32_t addr, uint32_t n) {
    uint32_t crc = 0xFFFFFFFF;
    for (uint32_t i = 0; i < n; i++) {
        crc ^= R8(addr + i);
        for (int k = 0; k < 8; k++) crc = (crc & 1) ? (crc >> 1) ^ 0xEDB88320u : crc >> 1;
    }
    return ~crc;
}
static void selftest(void) {
    launch_t *L = (launch_t *)LAUNCH_BASE;
    xil_printf("[selftest] launch block: magic %08x, %u entries, status %u, entry %u\r\n", L->magic, L->count, L->status, L->entry_launched);
    for (unsigned i = 0; i < L->count; i++) xil_printf("[selftest] entry %u = %s\r\n", i, (const char *)L->name[i]);
    xil_printf("[selftest] menu: %u bytes, crc %08x\r\n", loader_last_size(), crc_of(CORE_BASE, loader_last_size()));
    for (unsigned want = 0; want < 2; want++) {                   // both entries, one after the other
        L->req_entry = want; L->req_seq++;
        service_requests();
        L = (launch_t *)LAUNCH_BASE;
        xil_printf("[selftest] entry %u: status %u, err %u, launched %u, %u bytes, crc %08x\r\n", want, L->status, L->err, L->entry_launched,
                   loader_last_size(), crc_of(CORE_BASE, loader_last_size()));
    }
    L->req_entry = 99; L->req_seq++;                              // an entry that does not exist: back to the menu with an error
    service_requests();
    L = (launch_t *)LAUNCH_BASE;
    xil_printf("[selftest] bad request: status %u, err %u, launched %08x, %u bytes, crc %08x\r\n", L->status, L->err, L->entry_launched,
               loader_last_size(), crc_of(CORE_BASE, loader_last_size()));
    L->req_entry = LAUNCH_MENU; L->req_seq++;                     // return to the menu on request
    service_requests();
    L = (launch_t *)LAUNCH_BASE;
    xil_printf("[selftest] menu request: status %u, err %u, launched %08x, crc %08x\r\n", L->status, L->err, L->entry_launched, crc_of(CORE_BASE, loader_last_size()));
    xil_printf("[selftest] done\r\n");
}
#endif

// Boot from the card. Returns 0 only after the host took over the console, otherwise a LERR_* code.
static int sd_boot(void) {
    xil_printf("[fw] booting from the SD card\r\n");
    int e = loader_mount();
    if (e) return e;
    e = loader_manifest("boot.cfg");
    if (e) return e;

    uint32_t size = 0;
    e = loader_load_bitstream(&size);
    if (e) return e;
#ifdef SD_SELFTEST
    xil_printf("[fw] bitstream (%u bytes): programming skipped in the selftest\r\n", size);
#else
    xil_printf("[fw] programming the FPGA\r\n");
    if ((size & 3) || plat_bitstream_load(BIT_STAGE, size)) { xil_printf("[fw] bitstream load failed\r\n"); return LERR_BITSTREAM; }
    xil_printf("[fw] FPGA programmed\r\n");
#endif

    plat_button_init();
    sd_mode = 1;
    if (launch(LAUNCH_MENU) < 0) return LERR_MANIFEST;
#ifdef SD_SELFTEST
    selftest();
    for (;;) ;                           // no console loop: it polls the HDMI chip, which QEMU does not have
#endif
    console_loop();
    return 0;
}

int main(void) {
#ifndef NO_PS7_INIT
    int r = ps7_init();
#else
    int r = 0;
#endif
    plat_uart_init();
    XTime_SetTime(0);                    // starts the global timer, which usleep and the load timing use
    crc_init();
    xil_printf("\r\n[fw] ChrisPU firmware, ps7_init %s\r\n", r == 0 ? "ok" : "FAILED");

    int e = sd_boot();
    if (e) xil_printf("[fw] SD boot failed (error %d)\r\n", e);
    // A loader may have sent its first ping while the firmware was busy with the card: drop what is queued, so that the
    // answer to a stale command does not show up after the banner and shift every later reply
    while (plat_rx_ready()) plat_rx_byte();
    xil_printf("[fw] ready\r\n");                  // the loaders wait for exactly this text
    host_command_loop(host_start);
    return 0;                            // not reached
}
