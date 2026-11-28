// CoreMark port for the ChrisPU ZedBoard build: time from rdcycle (one tick = one core clock), console through the mailbox
// ring that the ARM firmware forwards to the UART. No libc. Everything is timed in core cycles, so CoreMark/MHz needs no clock.
#include <stdarg.h>
#include "coremark.h"
#include "core_portme.h"
#include "../common/boardmap.h"

#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

static inline ee_u32 rdcycle(void) { ee_u32 c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }

#define EE_TICKS_PER_SEC           CPU_HZ
#define SAMPLE_TIME_IMPLEMENTATION 1
static ee_u32 start_time_val, stop_time_val;

void start_time(void) { start_time_val = rdcycle(); }
void stop_time(void)  { stop_time_val = rdcycle(); }
CORE_TICKS get_time(void) { return stop_time_val - start_time_val; }
secs_ret time_in_secs(CORE_TICKS ticks) { return ticks / EE_TICKS_PER_SEC; }

ee_u32 default_num_contexts = 1;

// ---- console: the core writes the ring, the ARM firmware prints it ----
static void putc_(int c) {
    if (c == '\n') putc_('\r');                  // terminals need CR LF, or each line starts where the last ended
    mbox_t *m = (mbox_t *)MBOX_BASE;
    ee_u32 h = m->head;
    while (h - m->tail >= sizeof m->buf) { }      // ring full: wait for the ARM, nothing is lost and the timed part is not running
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void puts_(const char *s) { while (*s) putc_(*s++); }

// printf with %d %i %u %x %c %s, l modifier, width, 0 flag: all that CoreMark prints
static void putnum(unsigned long v, int base, int width, int zero, int neg) {
    char t[24]; int n = 0;
    do { t[n++] = "0123456789abcdef"[v % base]; v /= base; } while (v);
    if (neg) t[n++] = '-';
    for (int i = n; i < width; i++) putc_(zero ? '0' : ' ');
    while (n--) putc_(t[n]);
}
int ee_printf(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    for (; *fmt; fmt++) {
        if (*fmt != '%') { putc_(*fmt); continue; }
        int zero = 0, width = 0;
        fmt++;
        if (*fmt == '0') { zero = 1; fmt++; }
        while (*fmt >= '0' && *fmt <= '9') width = width * 10 + *fmt++ - '0';
        if (*fmt == 'l') fmt++;
        switch (*fmt) {
        case 'd': case 'i': { long v = va_arg(ap, long); putnum(v < 0 ? -(unsigned long)v : v, 10, width, zero, v < 0); break; }
        case 'u': putnum(va_arg(ap, unsigned long), 10, width, zero, 0); break;
        case 'x': putnum(va_arg(ap, unsigned long), 16, width, zero, 0); break;
        case 'c': putc_(va_arg(ap, int)); break;
        case 's': puts_(va_arg(ap, const char *)); break;
        case '%': putc_('%'); break;
        default: putc_('?'); break;
        }
    }
    va_end(ap);
    return 0;
}

// the compiler may call these, the libc is not linked
void *memset(void *d, int c, unsigned n) { unsigned char *p = d; while (n--) *p++ = (unsigned char)c; return d; }
void *memcpy(void *d, const void *s, unsigned n) { unsigned char *p = d; const unsigned char *q = s; while (n--) *p++ = *q++; return d; }

void portable_init(core_portable *p, int *argc, char *argv[]) { (void)argc; (void)argv; p->portable_id = 1; }
// main() calls this last: print the result from the timed run (ITERATIONS is fixed, so ticks / iterations is exact)
static void chrispu_report(ee_u32 iterations, ee_u32 ticks);
void portable_fini(core_portable *p) { p->portable_id = 0; chrispu_report(ITERATIONS, stop_time_val - start_time_val); }

// CoreMark/MHz x 1000 from the cycle counter only
static void chrispu_report(ee_u32 iterations, ee_u32 ticks) {
    unsigned long long x = (unsigned long long)iterations * 1000000ull * 1000ull / ticks;   // CoreMark/MHz x 1000
    ee_printf("[coremark] %lu iterations, %lu cycles, %lu.%03lu CoreMark/MHz\n",
              (unsigned long)iterations, (unsigned long)ticks, (unsigned long)(x / 1000), (unsigned long)(x % 1000));
}
