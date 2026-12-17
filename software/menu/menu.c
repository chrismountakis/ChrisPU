// Boot menu for the core, no libc. The ARM firmware starts it after it has programmed the FPGA; it shows the entries that
// the firmware read from boot.cfg on the SD card (the names are in the launch block, see software/common/boardmap.h), lets the
// user pick one with the buttons, and asks the firmware to load and start it by writing a request into the launch block.
//
//   BTNU / BTND   move the selection        BTNC or SW1   start the selected entry
//
// The picture is the indexed 320x200 frame buffer, doubled by the scaler like Doom's.
#include <stdint.h>
#include "../common/boardmap.h"
#include "font.h"

#ifndef HOST_TEST
#define REG(a)      (*(volatile uint32_t *)(a))
#define FB8         ((volatile uint8_t *)FB_BASE)
#define FB32        ((volatile uint32_t *)FB_BASE)
#define LAUNCH      ((launch_t *)LAUNCH_BASE)
#define MBOX        ((mbox_t *)MBOX_BASE)
#define SCALER(o)   REG(SCALER_BASE + (o))
#define GPIO_BTN    REG(GPIO_IN_BASE)
#define GPIO_SW     REG(GPIO_IN_BASE + 8)
static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
#endif

// ---- console text for the ARM to print (debug only)
static void putc_(int c) {
    mbox_t *m = MBOX;
    uint32_t h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void putdec(uint32_t v) { char b[11]; int n = 0; do { b[n++] = '0' + v % 10; v /= 10; } while (v); while (n) putc_(b[--n]); }

// ---- palette: the colour indices the menu draws with
enum { C_BG = 0, C_TEXT = 1, C_SEL = 2, C_TITLE = 3, C_DIM = 4, C_ERR = 5, C_LINE = 6 };
static const uint32_t palette[7] = { 0x000000, 0xF0F0F0, 0x2850B0, 0xFFD040, 0x909090, 0xFF6060, 0x404040 };

// ---- drawing into the frame buffer
static void fill_rect(int x, int y, int w, int h, int c) {
    for (int j = y; j < y + h; j++) for (int i = x; i < x + w; i++) FB8[j * FB_STRIDE + i] = (uint8_t)c;
}

static void draw_char(int x, int y, char ch, int c) {
    if (ch < 32 || ch > 126) ch = '?';
    const unsigned char *g = font_glyphs[ch - 32];
    for (int j = 0; j < FONT_H_; j++)
        for (int i = 0; i < FONT_W; i++)
            if (g[j] & (0x80 >> i) && x + i >= 0 && x + i < FB_WIDTH && y + j >= 0 && y + j < FB_HEIGHT) FB8[(y + j) * FB_STRIDE + x + i] = (uint8_t)c;
}

static void draw_text(int x, int y, const char *s, int c) {
    for (; *s; s++, x += FONT_W) draw_char(x, y, *s, c);
}

static int text_width(const char *s) { int n = 0; while (s[n]) n++; return n * FONT_W; }

// appends src to msg at position n (a string built by hand: the board has no C library, so no initialisers that need memset)
static int append(char *msg, int n, const char *src) { while (*src && n < 46) msg[n++] = *src++; msg[n] = 0; return n; }

// text centred in the frame (or in the band between x0 and x1)
static void draw_text_c(int y, const char *s, int c) { draw_text((FB_WIDTH - text_width(s)) / 2, y, s, c); }

// ---- screen layout (all in the 320x200 frame, everything centred)
#define TITLE_Y     4                      // "ChrisPU" at double size
#define SUB_Y       38
#define LINE_Y      58
#define LIST_Y      64
#define ROW_H       16
#define VISIBLE     7                      // entries shown at once, the list scrolls
#define MARGIN      14
#define FOOT_Y      184

static int count, sel, top;                // entries, selected entry, first visible entry
static uint32_t last_err, last_status;

static const char *err_text(uint32_t e) {          // at most 24 characters: the line is "Launch failed: " + this, 320 pixels wide
    switch (e) {
    case 1: return "SD card not readable";
    case 2: return "bad boot.cfg";
    case 3: return "file not found";
    case 4: return "SD read error";
    case 5: return "image too large";
    case 6: return "no such entry";
    default: return "error";
    }
}

static void draw_list(void) {
    fill_rect(0, LIST_Y - 2, FB_WIDTH, VISIBLE * ROW_H + 4, C_BG);
    for (int k = 0; k < VISIBLE && top + k < count; k++) {
        int i = top + k, y = LIST_Y + k * ROW_H;
        const char *name = (const char *)LAUNCH->name[i];
        if (i == sel) {
            fill_rect(MARGIN - 4, y, FB_WIDTH - 2 * (MARGIN - 4), ROW_H, C_SEL);
            draw_text(MARGIN, y, ">", C_TITLE);
        }
        draw_text(MARGIN + 2 * FONT_W, y, name, C_TEXT);
    }
    if (top > 0)                 draw_text(FB_WIDTH - MARGIN - FONT_W, LIST_Y - 18, "^", C_DIM);
    if (top + VISIBLE < count)   draw_text(FB_WIDTH - MARGIN - FONT_W, LIST_Y + VISIBLE * ROW_H + 2, "v", C_DIM);
}

// the title at double size: each character is drawn four times as big by drawing the glyph rows twice
static void draw_title(const char *t, int y, int c) {
    int x = (FB_WIDTH - 2 * text_width(t)) / 2;
    for (; *t; t++, x += 2 * FONT_W) {
        const unsigned char *g = font_glyphs[(*t < 32 || *t > 126) ? 31 : *t - 32];
        for (int j = 0; j < FONT_H_; j++)
            for (int i = 0; i < FONT_W; i++)
                if (g[j] & (0x80 >> i))
                    for (int b = 0; b < 2; b++) for (int a = 0; a < 2; a++) FB8[(y + 2 * j + b) * FB_STRIDE + x + 2 * i + a] = (uint8_t)c;
    }
}

static void draw_screen(void) {
    for (int i = 0; i < FB_STRIDE * FB_HEIGHT / 4; i++) FB32[i] = 0;          // clear to colour 0
    draw_title("ChrisPU", TITLE_Y, C_TITLE);
    draw_text_c(SUB_Y, count ? "Select a program" : "boot.cfg has no entries", C_DIM);
    fill_rect(MARGIN - 4, LINE_Y, FB_WIDTH - 2 * (MARGIN - 4), 1, C_LINE);
    if (last_status == LAUNCH_ST_ERROR) {
        char msg[48];
        int n = append(msg, 0, "Launch failed: ");
        append(msg, n, err_text(last_err));
        draw_text_c(FOOT_Y, msg, C_ERR);
    } else {
        draw_text_c(FOOT_Y, "UP/DOWN: move  CENTER: start", C_DIM);
    }
    draw_list();
}

static void move(int d) {
    if (!count) return;
    sel += d;
    if (sel < 0) sel = 0;
    if (sel >= count) sel = count - 1;
    if (sel < top) top = sel;
    if (sel >= top + VISIBLE) top = sel - VISIBLE + 1;
    draw_list();
}

// ---- the request: entry number first, then the sequence number the firmware watches
static void request(uint32_t entry) {
    launch_t *L = LAUNCH;
    L->req_entry = entry;
    L->req_seq = L->req_seq + 1;
}

static void init_video(void) {
    SCALER(SCALER_SRC_W) = FB_WIDTH;
    SCALER(SCALER_SRC_H) = FB_HEIGHT;
    SCALER(SCALER_SCALE) = 2;
    for (int i = 0; i < 256; i++) SCALER(SCALER_PAL + 4 * i) = i < 7 ? palette[i] : 0;
    SCALER(SCALER_CTRL) = 1;
}

// One step of the menu with the current buttons ({C, D, L, R, U} in bits 0..4) and switches. Returns 1 when a launch
// was requested. The buttons act on the press, not on the release or while held.
static uint32_t prev_btn, prev_sw;
static int menu_step(uint32_t btn, uint32_t sw) {
    uint32_t pb = btn & ~prev_btn, ps = sw & ~prev_sw;
    prev_btn = btn; prev_sw = sw;
    if (pb & 0x10) move(-1);                                   // BTNU
    if (pb & 0x02) move(+1);                                   // BTND
    if ((pb & 0x01) || (ps & 0x02)) {                          // BTNC or SW1
        if (!count) return 0;
        fill_rect(0, FOOT_Y - 2, FB_WIDTH, 18, C_BG);
        char msg[48];
        int n = append(msg, 0, "Loading ");
        append(msg, n, (const char *)LAUNCH->name[sel]);
        draw_text_c(FOOT_Y, msg, C_TITLE);
        puts_("menu: starting entry "); putdec((uint32_t)sel); puts_("\n");
        request((uint32_t)sel);
        return 1;
    }
    return 0;
}

static void menu_start(void) {
    init_video();
    launch_t *L = LAUNCH;
    count = (int)L->count;
    if (count > LAUNCH_MAX_ENTRIES) count = LAUNCH_MAX_ENTRIES;
    sel = top = 0;
    last_status = L->status;
    last_err = L->err;
    draw_screen();
    puts_("menu: "); putdec((uint32_t)count); puts_(" entries\n");
}

// Debounce: after a change of the buttons, the next ~30 ms are ignored. The time is an unsigned difference
// (now - last_change), which stays correct across the wrap of the 32-bit cycle counter (43 s at 100 MHz), and a flag
// remembers that a quiet period is running, so a press exactly one counter period after the last change is not mistaken
// for one inside it. (A signed compare against a stored deadline is wrong: after 21 s of idling the old deadline looks
// like it is in the future and the buttons are ignored.) menu_poll must be called all the time, as main() does.
#define QUIET_CYCLES (CPU_HZ / 33)
static uint32_t last_change;
static int quiet;

// Called all the time with the current cycle count, buttons and switches. Returns 1 when a launch was requested.
static int menu_poll(uint32_t now, uint32_t btn, uint32_t sw) {
    if (quiet) {
        if (now - last_change < QUIET_CYCLES) return 0;
        quiet = 0;
    }
    if (btn == prev_btn && sw == prev_sw) return 0;
    last_change = now;
    quiet = 1;
    return menu_step(btn, sw);
}

#ifndef HOST_TEST
int main(void) {
    puts_("menu: waiting for the launch block\n");
    while (LAUNCH->magic != LAUNCH_MAGIC) ;                    // the firmware writes the magic last
    menu_start();
    prev_btn = GPIO_BTN & 0x1F;                                // a button that is held at start does not count
    prev_sw = GPIO_SW & 0xFF;
    quiet = 0;
    for (;;)
        if (menu_poll(rdcycle(), GPIO_BTN & 0x1F, GPIO_SW & 0xFF)) for (;;) ;      // the firmware resets the core and loads the entry
}
#endif
