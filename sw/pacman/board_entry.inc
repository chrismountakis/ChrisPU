/*== BOARD ENTRY (replaces the sokol application callbacks) =============================================================

    The original frame() ran as many 60 Hz game ticks as the elapsed time called for and then drew once. Here a loop on the
    cycle counter runs exactly one tick and one draw per 60 Hz frame; the body of the tick is the one of the original frame().
    There is no sound output: the Namco sound chip emulation (snd_tick) still runs, its samples are just not played.
*/
#define BD_FRAME_CYCLES (CPU_HZ / 60)

#ifndef HOST_TEST
// the few C library functions the game and the compiler need
void *memset(void *d, int c, size_t n) { unsigned char *a = d; while (n--) *a++ = (unsigned char)c; return d; }
void *memcpy(void *d, const void *s, size_t n) { unsigned char *a = d; const unsigned char *b = s; while (n--) *a++ = *b++; return d; }
#endif

static void bd_putc(int c) {
    mbox_t *m = MBOX;
    uint32_t h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void bd_puts(const char *s) { while (*s) bd_putc(*s++); }
static void bd_putdec(uint32_t v) { char b[11]; int n = 0; do { b[n++] = '0' + v % 10; v /= 10; } while (v); while (n) bd_putc(b[--n]); }

// the buttons are the joystick: BTNU, BTND, BTNL, BTNR; any button or switch counts as "any key" (starts the game)
static void bd_poll_input(void) {
    if (!state.input.enabled) return;
    uint32_t btn = GPIO_BTN & 0x1F, sw = GPIO_SW & 0xFF;
    state.input.up    = (btn & 0x10) != 0;
    state.input.down  = (btn & 0x02) != 0;
    state.input.left  = (btn & 0x04) != 0;
    state.input.right = (btn & 0x08) != 0;
    state.input.anykey = (btn | sw) != 0;
}

// one 60 Hz tick and one draw
static void bd_frame(void) {
    bd_poll_input();
    state.timing.tick++;
    snd_tick();
    if (now(state.intro.started)) {
        state.gamestate = GAMESTATE_INTRO;
    }
    if (now(state.game.started)) {
        state.gamestate = GAMESTATE_GAME;
    }
    switch (state.gamestate) {
        case GAMESTATE_INTRO:
            intro_tick();
            break;
        case GAMESTATE_GAME:
            game_tick();
            break;
    }
    gfx_draw();
}

static void bd_init(void) {
    gfx_init();
    start(&state.intro.started);                                    // start into the intro screen
}

#ifndef HOST_TEST
int main(void) {
    bd_puts("pacman: starting\n");
    bd_init();
    uint32_t last = rdcycle(), frames = 0, started = last;
    for (;;) {
        uint32_t t = rdcycle();
        if (t - last < BD_FRAME_CYCLES) continue;
        last += BD_FRAME_CYCLES;
        if (t - last >= 4 * BD_FRAME_CYCLES) last = t;              // after a long stall do not run frames to catch up
        bd_frame();
        if (++frames % 300 == 0) {                                  // every 5 s the real frame rate (60.0 expected: the game runs at the speed of the arcade)
            uint32_t el = t - started; started = t;
            bd_puts("pacman: "); bd_putdec((uint32_t)(300ull * CPU_HZ * 10 / (el ? el : 1))); bd_puts(" tenths of frames/s\n");
        }
    }
}
#endif
