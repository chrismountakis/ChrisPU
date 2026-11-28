// Host test of the menu: the hardware (frame buffer, palette, buttons, launch block) is replaced by plain memory, the
// menu is driven with scripted button presses, and the screen is written out as PPM files (doubled like the scaler does).
// Build and run: ./host_test.sh   (writes build/host/*.ppm and prints the checks)
#define HOST_TEST
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include "../common/boardmap.h"

static uint8_t  fb_mem[FB_STRIDE * FB_HEIGHT] __attribute__((aligned(4)));
static uint32_t scaler_mem[0x500 / 4];
static launch_t launch_mem;
static mbox_t   mbox_mem;
static uint32_t cycle;
static uint32_t rdcycle(void) { return cycle += 1000; }

#define FB8         ((volatile uint8_t *)fb_mem)
#define FB32        ((volatile uint32_t *)fb_mem)
#define LAUNCH      (&launch_mem)
#define MBOX        (&mbox_mem)
#define SCALER(o)   scaler_mem[(o) / 4]
#define GPIO_BTN    0
#define GPIO_SW     0
#include "menu.c"

static int fails;
#define CHECK(c, what) do { int ok_ = (c); printf("%s  %s\n", ok_ ? "ok  " : "FAIL", what); if (!ok_) fails++; } while (0)

static void ppm(const char *name) {
    char path[256];
    snprintf(path, sizeof path, "build/host/%s.ppm", name);
    FILE *f = fopen(path, "wb");
    fprintf(f, "P6\n%d %d\n255\n", FB_WIDTH * 2, FB_HEIGHT * 2);
    for (int y = 0; y < FB_HEIGHT * 2; y++)
        for (int x = 0; x < FB_WIDTH * 2; x++) {
            uint32_t c = scaler_mem[SCALER_PAL / 4 + fb_mem[(y / 2) * FB_STRIDE + x / 2]];
            fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f);
        }
    fclose(f);
}

static void press(uint32_t btn) { menu_step(btn, 0); menu_step(0, 0); }       // a press and the release

static void set_entries(const char **names, int n, uint32_t status, uint32_t err) {
    memset(&launch_mem, 0, sizeof launch_mem);
    for (int i = 0; i < n; i++) { strncpy(launch_mem.name[i], names[i], LAUNCH_NAME_LEN - 1); }
    launch_mem.count = n; launch_mem.status = status; launch_mem.err = err; launch_mem.magic = LAUNCH_MAGIC;
    prev_btn = prev_sw = 0;
}

int main(void) {
    system("mkdir -p build/host");
    const char *four[] = { "Doom", "Hello (video test)", "Colour bars", "Linux (soon)" };
    set_entries(four, 4, LAUNCH_ST_IDLE, 0);
    menu_start();
    ppm("1_start");
    CHECK(count == 4 && sel == 0 && top == 0, "starts with 4 entries, first selected");
    CHECK(scaler_mem[SCALER_CTRL / 4] == 1 && scaler_mem[SCALER_SCALE / 4] == 2 && scaler_mem[SCALER_SRC_W / 4] == 320, "scaler set to 320x200 at 2x and enabled");
    CHECK(scaler_mem[SCALER_PAL / 4 + C_TITLE] == 0xFFD040, "palette written");

    press(0x02); press(0x02);                                   // BTND twice
    CHECK(sel == 2, "two presses of down select the third entry");
    press(0x10);                                                // BTNU
    CHECK(sel == 1, "up moves back");
    press(0x10); press(0x10);                                   // already at the top
    CHECK(sel == 0, "the selection stops at the first entry");
    for (int i = 0; i < 6; i++) press(0x02);
    CHECK(sel == 3, "the selection stops at the last entry");
    ppm("2_last_selected");

    menu_step(0x02, 0); menu_step(0x02, 0);                     // a held button counts once
    CHECK(sel == 3, "a held button does not repeat");
    menu_step(0, 0);

    press(0x10); press(0x10);                                   // entry 1
    CHECK(sel == 1, "selected entry 1");
    int r = menu_step(0x01, 0);                                 // BTNC
    CHECK(r == 1 && launch_mem.req_entry == 1 && launch_mem.req_seq == 1, "center starts entry 1: request written, sequence 1");
    ppm("3_loading");
    menu_step(0, 0);

    // SW1 starts too
    set_entries(four, 4, LAUNCH_ST_IDLE, 0);
    menu_start();
    press(0x02);
    r = menu_step(0, 0x02);
    CHECK(r == 1 && launch_mem.req_entry == 1, "SW1 starts the selected entry");

    // after a failed launch the firmware shows the menu again with the error
    set_entries(four, 4, LAUNCH_ST_ERROR, 3);
    menu_start();
    ppm("4_error");

    // more entries than fit: the list scrolls
    char nm[16][LAUNCH_NAME_LEN]; const char *many[16];
    for (int i = 0; i < 16; i++) { snprintf(nm[i], LAUNCH_NAME_LEN, "Program number %d", i + 1); many[i] = nm[i]; }
    set_entries(many, 16, LAUNCH_ST_IDLE, 0);
    menu_start();
    CHECK(count == 16, "16 entries are accepted");
    for (int i = 0; i < 10; i++) press(0x02);
    CHECK(sel == 10 && top == 10 - VISIBLE + 1, "the window follows the selection (selected 10, the last shown row)");
    ppm("5_scrolled");
    for (int i = 0; i < 20; i++) press(0x02);
    CHECK(sel == 15 && top == 15 - VISIBLE + 1, "scrolled to the end");
    for (int i = 0; i < 30; i++) press(0x10);
    CHECK(sel == 0 && top == 0, "scrolled back to the start");

    // no entries
    set_entries(four, 0, LAUNCH_ST_IDLE, 0);
    menu_start();
    CHECK(menu_step(0x01, 0) == 0, "center does nothing without entries");
    ppm("6_empty");

    // the real loop: menu_poll with the cycle counter. The buttons must work after any idle time, also across the wrap
    // of the 32-bit counter (43 s at 100 MHz). The old signed compare ignored them after 21 s of idling.
    set_entries(four, 4, LAUNCH_ST_IDLE, 0);
    menu_start();
    prev_btn = prev_sw = 0;
    quiet = 0;
    uint32_t t = 0;
    int ok_all = 1;
    static const uint32_t gaps_s[] = { 1, 5, 21, 22, 25, 30, 40, 43, 44, 60, 100, 200 };    // seconds of idling before a press
    for (unsigned round = 0; round < sizeof gaps_s / sizeof gaps_s[0]; round++) {
        t += 100000000u * gaps_s[round];
        sel = 0; top = 0;
        menu_poll(t, 0x02, 0);                                    // BTND pressed
        menu_poll(t + 5000000, 0, 0);                             // released 50 ms later
        menu_poll(t + 15000000, 0, 0);                            // the real loop polls all the time: the quiet time ends
        if (sel != 1) { ok_all = 0; printf("      press missed after %u s of idling\n", gaps_s[round]); }
    }
    CHECK(ok_all, "a button press is seen after 1 s .. 200 s of idling (the 32-bit counter wraps several times)");
    prev_btn = prev_sw = 0; quiet = 0; sel = 0; top = 0;
    menu_poll(1000, 0x02, 0);
    menu_poll(1000 + 100, 0, 0);                                   // a bounce 100 cycles later is inside the quiet time
    menu_poll(1000 + 200, 0x02, 0);                                // so this second press of the bounce is ignored
    CHECK(sel == 1, "contact bounce inside the quiet time counts once");
    last_change = 0xFFFFFF00u; quiet = 1; prev_btn = prev_sw = 0; sel = 0;
    CHECK(menu_poll(0xFFFFFF00u + 20, 0x02, 0) == 0 && sel == 0, "inside the quiet time right before the counter wraps: ignored");
    CHECK(menu_poll(0xFFFFFF00u + QUIET_CYCLES + 5, 0x02, 0) == 0 && sel == 1, "just after it, across the wrap: seen");

    printf(fails ? "\n%d CHECK(S) FAILED\n" : "\nALL OK\n", fails);
    return fails != 0;
}
