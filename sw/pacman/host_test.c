// Host test of the Pac-Man port: the real generated game (pacman_board.c) and our renderer run against fake hardware (frame
// buffer, palette, buttons, cycle counter). The screen is written out the way the scaler would show it.
// usage: host_test <last frame> <script> <dump frames>
//   script       "frame:buttons:switches,..."  buttons: BTNC 1, BTND 2, BTNL 4, BTNR 8, BTNU 16 (held from that frame on)
//   dump frames  "f1,f2,..." writes build/host/pacman_<frame>.ppm at those frames
#define HOST_TEST
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include "../common/boardmap.h"

static uint8_t  fb_mem[224 * 288] __attribute__((aligned(4)));
static uint32_t scaler_mem[0x500 / 4];
static mbox_t   mbox_mem;
static uint32_t host_btn, host_sw, cycles;
static uint32_t rdcycle(void) { return cycles; }
#define FB8         ((volatile uint8_t *)fb_mem)
#define FB32        ((volatile uint32_t *)fb_mem)
#define MBOX        (&mbox_mem)
#define SCALER(o)   scaler_mem[(o) / 4]
#define GPIO_BTN    host_btn
#define GPIO_SW     host_sw
#include "pacman_board.c"

static void dump(int frame) {
    char path[256]; snprintf(path, sizeof path, "build/host/pacman_%d.ppm", frame);
    FILE *f = fopen(path, "wb");
    fprintf(f, "P6\n224 288\n255\n");
    for (int i = 0; i < 224 * 288; i++) {
        uint32_t c = scaler_mem[SCALER_PAL / 4 + fb_mem[i]];
        fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f);
    }
    fclose(f);
}

int main(int argc, char **argv) {
    int last = argc > 1 ? atoi(argv[1]) : 600;
    const char *script = argc > 2 ? argv[2] : "";
    const char *dumps = argc > 3 ? argv[3] : "";
    system("mkdir -p build/host");
    bd_init();
    printf("scaler: src %ux%u scale %u ctrl %u\n", scaler_mem[SCALER_SRC_W / 4], scaler_mem[SCALER_SRC_H / 4], scaler_mem[SCALER_SCALE / 4], scaler_mem[SCALER_CTRL / 4]);
    for (int fr = 0; fr <= last; fr++) {
        for (const char *s = script; *s; ) {
            int a, b, c, n;
            if (sscanf(s, "%d:%d:%d%n", &a, &b, &c, &n) == 3) { if (a == fr) { host_btn = (uint32_t)b; host_sw = (uint32_t)c; } s += n; if (*s == ',') s++; } else break;
        }
        cycles += BD_FRAME_CYCLES;
        bd_frame();
        for (const char *s = dumps; *s; ) { int v, n; if (sscanf(s, "%d%n", &v, &n) == 1) { if (v == fr) dump(fr); s += n; if (*s == ',') s++; } else break; }
    }
    printf("ran %d frames, game state %d, tick %u\n", last, state.gamestate, state.timing.tick);
    return 0;
}
