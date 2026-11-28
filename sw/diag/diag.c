// Hardware bring-up probes for the core. Each step sets the LEDs (binary, LD0 = lowest bit) before it goes on, so after a
// hang the LEDs show the last step that finished. Build one of the two with -DDIAG_MBOX or -DDIAG_MEM (build_diag.sh).
//
// DIAG_MBOX: the console ring steps of putc, three times. LED = {call number 1..3, step}:
//   step 0 start of the call, 1 loaded head, 2 loaded tail, 3 stored the byte, 4 stored head.  0x01 first, 0xF0 all done
// DIAG_MEM: plain memory in the core's DDR region: LED 0x01 main, 0x03 load ok, 0x07 word store+load ok, 0x0F byte store ok,
//   0x1F halfword store ok, 0x3F 256 stores and loads ok, 0xFF all done, then the LEDs blink.
//   0xE1..0xE4: a read-back did not give what was written (1 word, 2 byte, 3 halfword, 4 the 256 words)
//
// DIAG_ORD: the pattern where diag_mem froze (a byte store followed at once by a word load of the same word), with variations.
//   Each test sets the LED to its code when it passed, 0xE0 | test number when a read-back was wrong. The failing case is last.
//   0x03 byte store, wait 0.1 s, word load of the same word     0x07 byte store, then at once a word load of another word
//   0x0F byte store, then at once a byte load of the same byte  0x1F halfword store, at once a word load of the same word
//   0x3F byte store, at once a word load of the same word (the case of diag_mem)   0x7F two byte stores, at once a word load
//   0xFF all done, then blinking
//
// DIAG_LOAD: byte and halfword loads, and the text loop of the hello program with an LED mark per character.
//   0x01 main, 0x03 pattern stored (word stores), then each byte load at offsets 0..7 (0x10 | offset when ok), each halfword load
//   at offsets 0,2,4,6 (0x20 | offset when ok). 0xC0 | offset: wrong byte, 0xD0 | offset: wrong halfword.
//   Then the string loop: 0x40 | index of the character just written to the console, 0x60 when the whole string is done,
//   0xFF all done then blinking.
#include <stdint.h>
#include "../common/boardmap.h"

#define REG(a) (*(volatile uint32_t *)(a))
#define SCRATCH 0x10200000u

static void led(uint32_t v) { REG(GPIO_LED_BASE) = v; }
static uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
#ifdef DIAG_FAST                                    // simulator builds: waits 5000 times shorter
#define WAIT_SCALE 5000
#else
#define WAIT_SCALE 1
#endif
static void wait_cycles(uint32_t n) { n /= WAIT_SCALE; uint32_t s = rdcycle(); while (rdcycle() - s < n) ; }
static void blink(void) { for (;;) { led(0xFF); wait_cycles(CPU_HZ / 4); led(0x00); wait_cycles(CPU_HZ / 4); } }

int main(void) {
    led(0x01);
#ifdef DIAG_MBOX
    volatile mbox_t *m = (volatile mbox_t *)MBOX_BASE;
    for (uint32_t call = 1; call <= 3; call++) {
        led(call << 4);
        uint32_t h = m->head;                       led((call << 4) | 1);
        uint32_t t = m->tail; (void)t;              led((call << 4) | 2);
        m->buf[h % sizeof m->buf] = 'a' + call;     led((call << 4) | 3);
        m->head = h + 1;                            led((call << 4) | 4);
        wait_cycles(CPU_HZ / 2);                    // time to look at the LEDs
    }
    led(0xF0);
    blink();
#endif
#ifdef DIAG_LOAD
    {
        volatile uint32_t *w = (volatile uint32_t *)SCRATCH;
        w[0] = 0x13121110; w[1] = 0x17161514;
        led(0x03);
        volatile uint8_t  *b = (volatile uint8_t *)SCRATCH;
        volatile uint16_t *h2 = (volatile uint16_t *)SCRATCH;
        for (uint32_t k = 0; k < 8; k++) {
            uint32_t v = b[k];
            if (v != 0x10 + k) { led(0xC0 | k); blink(); }
            led(0x10 | k);
        }
        for (uint32_t k = 0; k < 4; k++) {
            uint32_t v = h2[k];
            if (v != (((0x11 + 2 * k) << 8) | (0x10 + 2 * k))) { led(0xD0 | (2 * k)); blink(); }
            led(0x20 | (2 * k));
        }
        // the text loop of the hello program: a load of the next character, then the four operations of the console write
        static const char text[] = "hello from ChrisPU\n";
        volatile mbox_t *m = (volatile mbox_t *)MBOX_BASE;
        uint32_t i = 0;
        for (const char *s = text; *s; s++, i++) {
            uint32_t h = m->head;
            if (h - m->tail < sizeof m->buf) {
                m->buf[h % sizeof m->buf] = (unsigned char)*s;
                m->head = h + 1;
            }
            led(0x40 | i);
            wait_cycles(CPU_HZ / 10);                // slow enough to see the pattern change
        }
        led(0x60);
        wait_cycles(CPU_HZ / 2);
        led(0xFF);
        blink();
    }
#endif
#ifdef DIAG_ORD
    {
        volatile uint32_t *w = (volatile uint32_t *)SCRATCH;
        volatile uint8_t  *b = (volatile uint8_t *)SCRATCH;
        volatile uint16_t *s = (volatile uint16_t *)SCRATCH;
        w[0] = 0xA5A5A5A5; w[4] = 0x11111111;
        wait_cycles(CPU_HZ / 10);
        b[1] = 0x5A;
        wait_cycles(CPU_HZ / 10);                                     // the store is long done
        if (w[0] != 0xA5A55AA5) { led(0xE1); blink(); }
        led(0x03);
        b[2] = 0x66;
        if (w[4] != 0x11111111) { led(0xE2); blink(); }              // a word that has nothing to do with the store
        led(0x07);
        b[3] = 0x77;
        if (b[3] != 0x77) { led(0xE3); blink(); }                     // a load that fits the store exactly
        led(0x0F);
        s[1] = 0x1234;
        if (w[0] != 0x12345AA5) { led(0xE4); blink(); }               // halfword store, then the word
        led(0x1F);
        b[1] = 0x5B;
        if (w[0] != 0x12345BA5) { led(0xE5); blink(); }               // byte store, then the word: the failing case
        led(0x3F);
        b[0] = 0x01; b[1] = 0x02;
        if (w[0] != 0x12340201) { led(0xE6); blink(); }
        led(0x7F);
        wait_cycles(CPU_HZ / 2);
        led(0xFF);
        blink();
    }
#endif
#ifdef DIAG_MEM
    volatile uint32_t *w = (volatile uint32_t *)SCRATCH;
    volatile uint8_t  *b = (volatile uint8_t *)SCRATCH;
    volatile uint16_t *s = (volatile uint16_t *)SCRATCH;
    (void)w[0];                                     led(0x03);
    w[0] = 0xA5A5A5A5;
    if (w[0] != 0xA5A5A5A5) { led(0xE1); blink(); }
    led(0x07);
    b[1] = 0x5A;
    if (w[0] != 0xA5A55AA5) { led(0xE2); blink(); }
    led(0x0F);
    s[1] = 0x1234;
    if (w[0] != 0x12345AA5) { led(0xE3); blink(); }
    led(0x1F);
    for (uint32_t i = 0; i < 256; i++) w[16 + i] = i * 0x01010101u;
    for (uint32_t i = 0; i < 256; i++) if (w[16 + i] != i * 0x01010101u) { led(0xE4); blink(); }
    led(0x3F);
    wait_cycles(CPU_HZ / 2);
    led(0xFF);
    wait_cycles(CPU_HZ / 2);
    blink();
#endif
    for (;;) ;
}
