// doomgeneric port for the ChrisPU ZedBoard build: video through the VDMA frame buffer, buttons and switches
// through the AXI GPIO, time from rdcycle. No OS.
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include "doomgeneric.h"
#include "doomkeys.h"
#include "../common/boardmap.h"

#define REG(a) (*(volatile uint32_t *)(a))

// frames to run before exiting, 0 = run forever (set with -DMAX_FRAMES)
#ifndef MAX_FRAMES
#define MAX_FRAMES 0
#endif

extern int palette_changed;
extern uint32_t colors[256];        // struct color {b, g, r, a}: as a word it is 0x00RRGGBB, the frame buffer format

static uint32_t frames;

// ---- time ----
// 32-bit cycle deltas folded into milliseconds, correct as long as this is called more often than every 40 s
static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
static uint32_t last_cycle, cycle_rem, ms;

uint32_t DG_GetTicksMs(void) {
    uint32_t now = rdcycle();
    cycle_rem += now - last_cycle;
    last_cycle = now;
    ms += cycle_rem / (CPU_HZ / 1000);
    cycle_rem %= (CPU_HZ / 1000);
    return ms;
}

void DG_SleepMs(uint32_t t) {
    uint32_t end = DG_GetTicksMs() + t;
    while ((int32_t)(DG_GetTicksMs() - end) < 0) ;
}

// ---- video ----
// Doom's indexed 320x200 frame goes to the frame buffer as it is. The palette and the 2x scaling are done by
// indexed_scaler on the way to the screen, the CPU only copies 16,000 words and writes the palette when it changes
static void scaler_config(void) {
    REG(SCALER_BASE + SCALER_SRC_W) = DOOMGENERIC_RESX;
    REG(SCALER_BASE + SCALER_SRC_H) = DOOMGENERIC_RESY;
    REG(SCALER_BASE + SCALER_SCALE) = 2;
    REG(SCALER_BASE + SCALER_CTRL)  = 1;
}

// The ARM clears the frame buffer before it starts the core (every store here is a full DDR write)
void DG_Init(void) {
    last_cycle = rdcycle();
    scaler_config();
}

// every 16 frames: cycles per frame and frames per second (x10) on the console, from the cycle counter
static void report_fps(void) {
    static uint32_t last;
    if (frames & 15) return;
    uint32_t now = rdcycle(), cpf = (now - last) / 16;
    last = now;
    if (cpf) printf("[doom] frame %u: %u cycles/frame, %u.%u fps\n", (unsigned)frames, (unsigned)cpf, (unsigned)(1000000000u / cpf / 10), (unsigned)(1000000000u / cpf % 10));
}

void DG_DrawFrame(void) {
#ifndef SKIP_BLIT                      // SKIP_BLIT: measurement only, renders but does not touch the frame buffer
    if (palette_changed) {
        for (int i = 0; i < 256; i++) REG(SCALER_BASE + SCALER_PAL + 4 * i) = colors[i];
        palette_changed = 0;
    }
    if (((uintptr_t)DG_ScreenBuffer & 3) == 0) {
        const uint32_t *s = (const uint32_t *)DG_ScreenBuffer;
        volatile uint32_t *d = (volatile uint32_t *)FB_BASE;
        for (int i = 0; i < FB_BYTES / 4; i++) d[i] = s[i];
    } else {
        const uint8_t *s = (const uint8_t *)DG_ScreenBuffer;
        volatile uint8_t *d = (volatile uint8_t *)FB_BASE;
        for (int i = 0; i < FB_BYTES; i++) d[i] = s[i];
    }
#endif
    frames++;
    REG(GPIO_LED_BASE) = frames;
    report_fps();
}

// ---- input: buttons {C, D, L, R, U} and switches SW0..SW7 become key presses ----
static const unsigned char btn_key[5] = { KEY_FIRE, KEY_DOWNARROW, KEY_LEFTARROW, KEY_RIGHTARROW, KEY_UPARROW };
static const unsigned char sw_key[8]  = { KEY_USE, KEY_ENTER, KEY_ESCAPE, KEY_RSHIFT, 'y', KEY_RALT, ',', '.' };
static uint32_t prev_in;            // {switches, buttons} as last reported

int DG_GetKey(int *pressed, unsigned char *key) {
    uint32_t now = (REG(GPIO_IN_BASE + 8) & 0xff) << 5 | (REG(GPIO_IN_BASE) & 0x1f);
    uint32_t diff = now ^ prev_in;
    if (!diff) return 0;
    int i = __builtin_ctz(diff);
    prev_in ^= 1u << i;
    *pressed = (now >> i) & 1;
    *key = i < 5 ? btn_key[i] : sw_key[i - 5];
    return 1;
}

void DG_SetWindowTitle(const char *title) {}

int main(void) {
#ifdef TIMEDEMO
    char *argv[] = { "doom", "-iwad", "doom1.wad", "-timedemo", "demo1", 0 };
    doomgeneric_Create(5, argv);
#else
    char *argv[] = { "doom", "-iwad", "doom1.wad", 0 };
    doomgeneric_Create(3, argv);
#endif
    while (MAX_FRAMES == 0 || frames < MAX_FRAMES) doomgeneric_Tick();
    return 0;
}
