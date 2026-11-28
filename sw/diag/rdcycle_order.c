// rdcycle must never go backwards in program order. Reads the counter in groups, mixed with loads, stores and branches so the
// scheduler has reasons to reorder them, and counts every pair where the later read is smaller than the earlier one (or the
// difference is absurdly large). Prints the count on the console, result 0 means correct. The program ends with the halt word.
#include <stdint.h>
#include "../common/boardmap.h"

#define REG(a) (*(volatile uint32_t *)(a))
#define SCRATCH 0x10200000u

static void putc_(int c) {
    mbox_t *m = (mbox_t *)MBOX_BASE;
    uint32_t h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void putdec(uint32_t v) { char t[12]; int n = 0; do { t[n++] = '0' + v % 10; v /= 10; } while (v); while (n--) putc_(t[n]); }
static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }

int main(void) {
    volatile uint32_t *w = (volatile uint32_t *)SCRATCH;
    uint32_t viol = 0, pairs = 0;
    for (uint32_t i = 0; i < 4000; i++) {
        uint32_t a = rdcycle();
        w[i & 15] = a;
        uint32_t x = w[(i + 3) & 15];
        uint32_t b = rdcycle();
        if (x & 1) w[(i + 1) & 15] = x;
        uint32_t c = rdcycle();
        uint32_t d = rdcycle();
        pairs += 3;
        if (b - a > 100000) viol++;
        if (c - b > 100000) viol++;
        if (d - c > 100000) viol++;
    }
    // the wait loop of the probes: it must really wait
    uint32_t short_waits = 0;
    for (uint32_t k = 0; k < 300; k++) {
        uint32_t s = rdcycle();
        while (rdcycle() - s < 400) ;
        uint32_t e = rdcycle();
        if (e - s < 400 || e - s > 100000) short_waits++;
    }
    puts_("rdcycle order: reversed pairs "); putdec(viol);
    puts_(" of "); putdec(pairs);
    puts_(", wait loops that ended early or ran away "); putdec(short_waits);
    puts_("\n");
    for (volatile uint32_t d = 0; d < 3000; d++) ;       // let the console drain before the halt word
    return 0;
}
