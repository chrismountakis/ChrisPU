// Board bring-up program for the core, no libc. It shows that the pieces around the core work, in order:
//   1. the console ring (the ARM prints the text)
//   2. the video chain: a palette ramp and a gradient with a white frame go to the scaler and the frame buffer, the
//      screen should show a horizontal colour gradient with a frame
//   3. the buttons and switches (printed twice a second, and the LEDs show them) and the cycle counter
#include <stdint.h>
#include "../common/boardmap.h"

#ifndef HELLO_PERIOD
#define HELLO_PERIOD (CPU_HZ / 2)     // cycles between the status lines; the simulator build uses a short one
#endif

#define REG(a) (*(volatile uint32_t *)(a))

static void putc_(int c) {
    mbox_t *m = (mbox_t *)MBOX_BASE;
    uint32_t h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void puthex(uint32_t v, int digits) { for (int i = 4 * (digits - 1); i >= 0; i -= 4) putc_("0123456789abcdef"[(v >> i) & 15]); }
static uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }

// Progress marks on the LEDs, so the state is visible even when the console says nothing:
//   0x01 the core runs and reaches main        0x03 first console line written
//   0x07 palette and frame buffer pattern written (the screen shows the gradient now)
//   0x0F second console line written           then the LEDs show the switches xor a counter xor the buttons
static void mark(uint32_t v) { REG(GPIO_LED_BASE) = v; }

int main(void) {
    mark(0x01);
    puts_("hello from ChrisPU\n");
    mark(0x03);

    REG(SCALER_BASE + SCALER_SRC_W) = FB_WIDTH;
    REG(SCALER_BASE + SCALER_SRC_H) = FB_HEIGHT;
    REG(SCALER_BASE + SCALER_SCALE) = 2;
    REG(SCALER_BASE + SCALER_CTRL)  = 1;

    // palette: entry i = red i, green 255-i, blue 2*i, except the last entry which is white
    for (int i = 0; i < 256; i++)
        REG(SCALER_BASE + SCALER_PAL + 4 * i) = i == 255 ? 0xFFFFFF : ((uint32_t)i << 16) | ((uint32_t)(255 - i) << 8) | ((2 * i) & 255);

    // frame: a gradient from left to right, a white frame around the edge
    volatile uint32_t *fb = (volatile uint32_t *)FB_BASE;
    for (int y = 0; y < FB_HEIGHT; y++)
        for (int xw = 0; xw < FB_WIDTH / 4; xw++) {
            uint32_t w = 0;
            for (int k = 0; k < 4; k++) {
                int x = 4 * xw + k;
                uint32_t idx = (x * 13) >> 4;                       // 0 .. 253
                if (x < 4 || x >= FB_WIDTH - 4 || y < 4 || y >= FB_HEIGHT - 4) idx = 255;
                w |= idx << (8 * k);
            }
            fb[y * (FB_STRIDE / 4) + xw] = w;
        }
    mark(0x07);
    puts_("video pattern written\n");
    mark(0x0F);

    uint32_t last = rdcycle();
    for (uint32_t n = 0;; ) {
        uint32_t now = rdcycle();
        if (now - last < HELLO_PERIOD) continue;
        last = now;
        uint32_t btn = REG(GPIO_IN_BASE) & 0x1F, sw = REG(GPIO_IN_BASE + 8) & 0xFF;
        REG(GPIO_LED_BASE) = sw ^ (n++ & 0xFF) ^ btn;
        puts_("btn="); puthex(btn, 2); puts_(" sw="); puthex(sw, 2);
        puts_(" shown="); puthex(REG(SCALER_BASE + SCALER_STATUS) >> 16, 4);
        puts_(" cycles="); puthex(now, 8); putc_('\n');
    }
}
