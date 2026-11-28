// Colour-order test for the VGA chain, no libc. Eight vertical bars with known palette colours (0x00RRGGBB):
// red, green, blue, white, yellow, cyan, magenta, grey. Compare what the monitor shows with this list.
#include <stdint.h>
#include "../common/boardmap.h"

#define REG(a) (*(volatile uint32_t *)(a))

static const uint32_t bar[8] = { 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF, 0xFFFF00, 0x00FFFF, 0xFF00FF, 0x808080 };

int main(void) {
    REG(GPIO_LED_BASE) = 0x01;
    REG(SCALER_BASE + SCALER_SRC_W) = FB_WIDTH;
    REG(SCALER_BASE + SCALER_SRC_H) = FB_HEIGHT;
    REG(SCALER_BASE + SCALER_SCALE) = 2;
    REG(SCALER_BASE + SCALER_CTRL)  = 1;
    for (int i = 0; i < 256; i++) REG(SCALER_BASE + SCALER_PAL + 4 * i) = bar[i & 7];

    volatile uint32_t *fb = (volatile uint32_t *)FB_BASE;
    for (int y = 0; y < FB_HEIGHT; y++)
        for (int xw = 0; xw < FB_WIDTH / 4; xw++) {
            uint32_t idx = (4 * xw) / (FB_WIDTH / 8);            // 40 pixels per bar, 4 pixels per word
            fb[y * (FB_STRIDE / 4) + xw] = idx * 0x01010101u;
        }
    REG(GPIO_LED_BASE) = 0x07;
    for (;;) ;
}
