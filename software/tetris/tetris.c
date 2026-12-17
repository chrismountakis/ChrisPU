// Tetris for the ChrisPU board, no libc. Native program: coloured pieces through the palette, a level to start
// from, next piece, ghost piece, line-clear flash, auto-repeat on the buttons, 60 frames per second.
//
//   title screen   BTNL / BTNR  level 0..9      BTNU / BTND  ghost piece on / off      BTNC  start
//   playing        BTNL / BTNR  move (hold to repeat)     BTND  soft drop (hold)     BTNU  rotate clockwise
//                  BTNC         hard drop                 flip SW0  rotate counter-clockwise      SW7 up  pause
//   game over      BTNC         back to the title screen          (a PS push button returns to the menu, handled by the firmware)
//
// The game logic (tetris_frame) takes the buttons and returns; drawing keeps a copy of what is on the screen and redraws only
// the cells and numbers that changed, with word stores. The playfield is 10x20 cells of 8x8 pixels in the 320x200 frame.
#include <stdint.h>
#include "../common/boardmap.h"
#include "../menu/font.h"

#ifndef HOST_TEST
#define REG(a)      (*(volatile uint32_t *)(a))
#define FB8         ((volatile uint8_t *)FB_BASE)
#define FB32        ((volatile uint32_t *)FB_BASE)
#define MBOX        ((mbox_t *)MBOX_BASE)
#define SCALER(o)   REG(SCALER_BASE + (o))
#define GPIO_BTN    REG(GPIO_IN_BASE)
#define GPIO_SW     REG(GPIO_IN_BASE + 8)
static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
#endif

static void putc_(int c) {
    mbox_t *m = MBOX;
    uint32_t h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void putdec(uint32_t v) { char b[11]; int n = 0; do { b[n++] = '0' + v % 10; v /= 10; } while (v); while (n) putc_(b[--n]); }

// ---------------------------------------------------------------------------------------------------------------
// Palette. Piece p (1..7) uses three entries for a bevelled block: base 8+p, light 16+p, dark 24+p.
enum { C_BG = 0, C_TEXT = 1, C_DIM = 2, C_TITLE = 3, C_RED = 4, C_GHOST = 5, C_FRAME = 6 };
static const uint32_t piece_color[8][3] = {            // base, light, dark
    { 0, 0, 0 },
    { 0x00D8D8, 0x80FFFF, 0x007070 },                  // 1 I cyan
    { 0xE8D000, 0xFFFF80, 0x707000 },                  // 2 O yellow
    { 0xA040E0, 0xD090FF, 0x501C70 },                  // 3 T purple
    { 0x30D030, 0x90FF90, 0x187018 },                  // 4 S green
    { 0xE03030, 0xFF9090, 0x701818 },                  // 5 Z red
    { 0x3050F0, 0x90A0FF, 0x182878 },                  // 6 J blue
    { 0xF08020, 0xFFC080, 0x784010 },                  // 7 L orange
};

// Pieces: four rotations each as a 4x4 bitmap, the top left cell is bit 15, rows run left to right.
static const uint16_t shape[8][4] = {
    { 0, 0, 0, 0 },
    { 0x0F00, 0x2222, 0x00F0, 0x4444 },                // I
    { 0x6600, 0x6600, 0x6600, 0x6600 },                // O
    { 0x4E00, 0x4640, 0x0E40, 0x4C40 },                // T
    { 0x6C00, 0x4620, 0x06C0, 0x8C40 },                // S
    { 0xC600, 0x2640, 0x0C60, 0x4C80 },                // Z
    { 0x8E00, 0x6440, 0x0E20, 0x44C0 },                // J
    { 0x2E00, 0x4460, 0x0E80, 0xC440 },                // L
};

#define W 10
#define H 20
#define CELL 8
#define FX 120                                         // playfield position in the frame
#define FY 20
#define FRAME_CYCLES (CPU_HZ / 60)

// frames per row of gravity for each level (the NES speeds)
static const uint8_t gravity[30] = { 48, 43, 38, 33, 28, 23, 18, 13, 8, 6, 5, 5, 5, 4, 4, 4, 3, 3, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1 };

// ---------------------------------------------------------------------------------------------------------------
// Game state
enum { ST_TITLE, ST_PLAY, ST_CLEAR, ST_OVER };
static struct {
    uint8_t board[H][W];                               // 0 empty, 1..7 locked piece
    int state, paused;
    int piece, rot, px, py, next;                      // active piece and its position (px, py = top left of the 4x4 box)
    int level, start_level, lines, ghost_on;
    uint32_t score;
    int gravity_count, lock_count, lock_resets;
    int das_dir, das_count;                            // auto-repeat of left/right
    int clear_count, clear_rows;                       // line clear flash: frames left, bitmask of the rows
    uint8_t bag[7]; int bag_pos;
    uint32_t rng;
    uint32_t prev_btn, prev_sw;
    int over_drawn, pause_drawn;
} g;

static uint32_t rnd(void) { g.rng ^= g.rng << 13; g.rng ^= g.rng >> 17; g.rng ^= g.rng << 5; return g.rng; }

static int next_from_bag(void) {                        // 7-bag: every piece once per seven
    if (g.bag_pos >= 7) {
        for (int i = 0; i < 7; i++) g.bag[i] = (uint8_t)(i + 1);
        for (int i = 6; i > 0; i--) { int j = (int)(rnd() % (uint32_t)(i + 1)); uint8_t t = g.bag[i]; g.bag[i] = g.bag[j]; g.bag[j] = t; }
        g.bag_pos = 0;
    }
    return g.bag[g.bag_pos++];
}

static int collides(int piece, int rot, int px, int py) {
    uint16_t m = shape[piece][rot & 3];
    for (int r = 0; r < 4; r++)
        for (int c = 0; c < 4; c++)
            if (m & (0x8000 >> (r * 4 + c))) {
                int x = px + c, y = py + r;
                if (x < 0 || x >= W || y >= H) return 1;
                if (y >= 0 && g.board[y][x]) return 1;
            }
    return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// Drawing: what is on the screen is remembered, only differences are drawn
static uint32_t block_word[8][8][2];                   // piece colour, row of the block, two words of four pixels
static uint8_t  shown[H][W];                           // 0..7 piece, 8 ghost, 9 flash, 255 = unknown
static uint8_t  shown_next[16];
static int      shown_next_piece = -1;
static uint32_t shown_score = 0xFFFFFFFF, shown_level = 0xFFFFFFFF, shown_lines = 0xFFFFFFFF;

static void fill_rect(int x, int y, int w, int h, int c) {
    for (int j = y; j < y + h; j++) for (int i = x; i < x + w; i++) FB8[j * FB_STRIDE + i] = (uint8_t)c;
}
static void draw_char(int x, int y, char ch, int c, int s) {
    if (ch < 32 || ch > 126) ch = '?';
    const unsigned char *gl = font_glyphs[ch - 32];
    for (int j = 0; j < FONT_H_; j++)
        for (int i = 0; i < FONT_W; i++)
            if (gl[j] & (0x80 >> i))
                for (int b = 0; b < s; b++) for (int a = 0; a < s; a++) {
                    int xx = x + i * s + a, yy = y + j * s + b;
                    if (xx >= 0 && xx < FB_WIDTH && yy >= 0 && yy < FB_HEIGHT) FB8[yy * FB_STRIDE + xx] = (uint8_t)c;
                }
}
static void draw_text(int x, int y, const char *t, int c, int s) { for (; *t; t++, x += FONT_W * s) draw_char(x, y, *t, c, s); }
static int text_width(const char *t, int s) { int n = 0; while (t[n]) n++; return n * FONT_W * s; }
static void draw_text_c(int y, const char *t, int c, int s) { draw_text((FB_WIDTH - text_width(t, s)) / 2, y, t, c, s); }
// a string built by hand (the board has no C library, so no initialisers that need memset)
static int append(char *m, int n, const char *src) { while (*src && n < 46) m[n++] = *src++; m[n] = 0; return n; }
static void draw_num(int x, int y, uint32_t v, int digits) {       // right aligned in a clear box
    char b[12];
    for (int i = 0; i < digits; i++) { b[digits - 1 - i] = '0' + (char)(v % 10); v /= 10; }
    b[digits] = 0;
    fill_rect(x, y, digits * FONT_W, FONT_H_, C_BG);
    draw_text(x, y, b, C_TEXT, 1);
}

static void init_blocks(void) {
    for (int p = 1; p <= 7; p++) {
        uint8_t base = (uint8_t)(8 + p), light = (uint8_t)(16 + p), dark = (uint8_t)(24 + p);
        for (int r = 0; r < CELL; r++) {
            uint8_t px[CELL];
            for (int c = 0; c < CELL; c++) px[c] = (r == 0 || c == 0) ? light : (r == CELL - 1 || c == CELL - 1) ? dark : base;
            for (int h = 0; h < 2; h++)
                block_word[p][r][h] = px[4 * h] | (px[4 * h + 1] << 8) | ((uint32_t)px[4 * h + 2] << 16) | ((uint32_t)px[4 * h + 3] << 24);
        }
    }
}

// a cell of the playfield at pixel position (x, y): piece colour 1..7, 0 empty, 8 ghost outline, 9 flash
static void draw_block(int x, int y, int what) {
    volatile uint32_t *w = &FB32[(y * FB_STRIDE + x) / 4];
    for (int r = 0; r < CELL; r++, w += FB_STRIDE / 4) {
        if (what >= 1 && what <= 7)       { w[0] = block_word[what][r][0]; w[1] = block_word[what][r][1]; }
        else if (what == 9)               { w[0] = w[1] = 0x01010101u * C_TEXT; }
        else if (what == 8)               { int edge = (r == 0 || r == CELL - 1);                    // ghost: only an outline
                                            w[0] = edge ? 0x01010101u * C_GHOST : (uint32_t)C_GHOST;
                                            w[1] = edge ? 0x01010101u * C_GHOST : ((uint32_t)C_GHOST << 24); }
        else                              { w[0] = w[1] = 0; }
    }
}

static void init_video(void) {
    SCALER(SCALER_SRC_W) = FB_WIDTH;
    SCALER(SCALER_SRC_H) = FB_HEIGHT;
    SCALER(SCALER_SCALE) = 2;
    for (int i = 0; i < 256; i++) SCALER(SCALER_PAL + 4 * i) = 0;
    static const uint32_t base[7] = { 0x000000, 0xF0F0F0, 0x707070, 0xFFD040, 0xFF5050, 0x5A5A5A, 0x9090A0 };
    for (int i = 0; i < 7; i++) SCALER(SCALER_PAL + 4 * i) = base[i];
    for (int p = 1; p <= 7; p++) for (int k = 0; k < 3; k++) SCALER(SCALER_PAL + 4 * (8 * (k + 1) + p)) = piece_color[p][k];
    SCALER(SCALER_CTRL) = 1;
    init_blocks();
}

static void clear_screen(void) { for (int i = 0; i < FB_STRIDE * FB_HEIGHT / 4; i++) FB32[i] = 0; }

static void draw_title(void) {
    clear_screen();
    draw_text_c(10, "TETRIS", C_TITLE, 3);
    for (int p = 1; p <= 7; p++) {                                            // the seven pieces as a row of blocks
        uint16_t m = shape[p][0];
        for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
            if (m & (0x8000 >> (r * 4 + c))) draw_block(34 + (p - 1) * 36 + c * CELL, 68 + r * CELL, p);
    }
    draw_text_c(112, "Start level", C_DIM, 1);
    draw_text_c(182, "L/R level  U/D ghost  CENTER start", C_DIM, 1);
}

static const char *level_name(int l) { return l <= 2 ? "EASY" : l <= 5 ? "NORMAL" : l <= 8 ? "HARD" : "INSANE"; }

static void draw_title_values(void) {
    char m[48]; char d[2] = { (char)('0' + g.start_level), 0 };
    int n = append(m, 0, "<  "); n = append(m, n, d); n = append(m, n, "  >   "); append(m, n, level_name(g.start_level));
    fill_rect(0, 130, FB_WIDTH, 16, C_BG);
    draw_text_c(130, m, g.start_level > 5 ? C_RED : C_TEXT, 1);
    n = append(m, 0, "Ghost piece: "); append(m, n, g.ghost_on ? "ON" : "OFF");
    fill_rect(0, 152, FB_WIDTH, 16, C_BG);
    draw_text_c(152, m, C_TEXT, 1);
}

static void draw_playscreen(void) {
    clear_screen();
    fill_rect(FX - 3, FY - 3, W * CELL + 6, 2, C_FRAME);
    fill_rect(FX - 3, FY + H * CELL + 1, W * CELL + 6, 2, C_FRAME);
    fill_rect(FX - 3, FY - 3, 2, H * CELL + 6, C_FRAME);
    fill_rect(FX + W * CELL + 1, FY - 3, 2, H * CELL + 6, C_FRAME);
    draw_text(12, 20, "SCORE", C_DIM, 1);
    draw_text(12, 68, "LEVEL", C_DIM, 1);
    draw_text(12, 116, "LINES", C_DIM, 1);
    draw_text(FX + W * CELL + 16, 20, "NEXT", C_DIM, 1);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) shown[y][x] = 255;
    for (int i = 0; i < 16; i++) shown_next[i] = 255;
    shown_next_piece = -1;
    shown_score = shown_level = shown_lines = 0xFFFFFFFF;
}

static void draw_gameover(void) {
    fill_rect(FX, FY + 52, W * CELL, 56, C_BG);
    draw_text(FX + (W * CELL - text_width("GAME OVER", 1)) / 2, FY + 58, "GAME OVER", C_RED, 1);
    draw_text(FX + (W * CELL - text_width("BTNC again", 1)) / 2, FY + 80, "BTNC again", C_DIM, 1);
}

// The playfield as it should look now: locked cells, the ghost, the active piece, the flashing rows
static void draw_field(void) {
    uint8_t want[H][W];
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) want[y][x] = g.board[y][x];
    if (g.state == ST_PLAY || g.state == ST_CLEAR) {
        if (g.state == ST_PLAY) {
            if (g.ghost_on) {
                int gy = g.py;
                while (!collides(g.piece, g.rot, g.px, gy + 1)) gy++;
                uint16_t m = shape[g.piece][g.rot & 3];
                for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
                    if (m & (0x8000 >> (r * 4 + c))) { int x = g.px + c, y = gy + r; if (y >= 0 && y < H && x >= 0 && x < W && !want[y][x]) want[y][x] = 8; }
            }
            uint16_t m = shape[g.piece][g.rot & 3];
            for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
                if (m & (0x8000 >> (r * 4 + c))) { int x = g.px + c, y = g.py + r; if (y >= 0 && y < H && x >= 0 && x < W) want[y][x] = (uint8_t)g.piece; }
        } else if ((g.clear_count / 4) % 2 == 0) {
            for (int y = 0; y < H; y++) if (g.clear_rows & (1 << y)) for (int x = 0; x < W; x++) want[y][x] = 9;
        }
    }
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        if (want[y][x] != shown[y][x]) { shown[y][x] = want[y][x]; draw_block(FX + x * CELL, FY + y * CELL, want[y][x]); }
}

static void draw_stats(void) {
    if (g.score != shown_score)           { shown_score = g.score;           draw_num(12, 38, g.score, 7); }
    if ((uint32_t)g.level != shown_level) { shown_level = (uint32_t)g.level; draw_num(12, 86, (uint32_t)g.level, 2); }
    if ((uint32_t)g.lines != shown_lines) { shown_lines = (uint32_t)g.lines; draw_num(12, 134, (uint32_t)g.lines, 4); }
    if (g.next != shown_next_piece) {
        shown_next_piece = g.next;
        int bx = FX + W * CELL + 16, by = 42;                                    // the box is 4x4 cells
        fill_rect(bx - 2, by - 2, 4 * CELL + 4, 4 * CELL + 4, C_BG);
        uint16_t m = shape[g.next][0];
        int minr = 4, maxr = -1, minc = 4, maxc = -1;
        for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
            if (m & (0x8000 >> (r * 4 + c))) { if (r < minr) minr = r; if (r > maxr) maxr = r; if (c < minc) minc = c; if (c > maxc) maxc = c; }
        int ox = bx + (4 - (maxc - minc + 1)) * CELL / 2 - minc * CELL, oy = by + (4 - (maxr - minr + 1)) * CELL / 2 - minr * CELL;
        for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
            if (m & (0x8000 >> (r * 4 + c))) draw_block(ox + c * CELL, oy + r * CELL, g.next);
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Game logic
static void spawn(void) {
    g.piece = g.next;
    g.next = next_from_bag();
    g.rot = 0; g.px = 3; g.py = -1;
    g.gravity_count = 0; g.lock_count = 0; g.lock_resets = 0;
    if (collides(g.piece, g.rot, g.px, g.py)) { g.state = ST_OVER; }
}

static void new_game(void) {
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) g.board[y][x] = 0;
    g.score = 0; g.lines = 0; g.level = g.start_level; g.paused = 0;
    g.bag_pos = 7; g.das_dir = 0; g.das_count = 0; g.clear_count = 0; g.clear_rows = 0;
    g.next = next_from_bag();
    g.state = ST_PLAY; g.over_drawn = 0; g.pause_drawn = 0;
    spawn();
}

static int try_move(int dx, int dy) {
    if (collides(g.piece, g.rot, g.px + dx, g.py + dy)) return 0;
    g.px += dx; g.py += dy;
    return 1;
}

static void reset_lock_on_move(void) { if (g.lock_count && g.lock_resets < 15) { g.lock_count = 0; g.lock_resets++; } }

static void try_rotate(int dir) {
    int nr = (g.rot + dir) & 3;
    static const int8_t kick[6][2] = { {0, 0}, {-1, 0}, {1, 0}, {-2, 0}, {2, 0}, {0, -1} };    // simple wall and floor kicks
    for (int k = 0; k < 6; k++)
        if (!collides(g.piece, nr, g.px + kick[k][0], g.py + kick[k][1])) {
            g.rot = nr; g.px += kick[k][0]; g.py += kick[k][1];
            reset_lock_on_move();
            return;
        }
}

static void lock_piece(void) {
    uint16_t m = shape[g.piece][g.rot & 3];
    for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++)
        if (m & (0x8000 >> (r * 4 + c))) { int x = g.px + c, y = g.py + r; if (y >= 0 && y < H && x >= 0 && x < W) g.board[y][x] = (uint8_t)g.piece; }
    g.clear_rows = 0;
    int n = 0;
    for (int y = 0; y < H; y++) {
        int full = 1;
        for (int x = 0; x < W; x++) if (!g.board[y][x]) full = 0;
        if (full) { g.clear_rows |= 1 << y; n++; }
    }
    if (n) { g.state = ST_CLEAR; g.clear_count = 24; g.das_dir = 0; }
    else   { spawn(); }
}

static void finish_clear(void) {
    int n = 0;
    for (int y = H - 1, dst = H - 1; y >= 0; y--) {
        if (g.clear_rows & (1 << y)) { n++; continue; }
        if (dst != y) for (int x = 0; x < W; x++) g.board[dst][x] = g.board[y][x];
        dst--;
    }
    for (int y = 0; y < n; y++) for (int x = 0; x < W; x++) g.board[y][x] = 0;
    static const uint16_t pts[5] = { 0, 40, 100, 300, 1200 };
    g.score += (uint32_t)pts[n] * (uint32_t)(g.level + 1);
    g.lines += n;
    int lvl = g.start_level + g.lines / 10;
    g.level = lvl > 29 ? 29 : lvl;
    g.clear_rows = 0;
    g.state = ST_PLAY;
    spawn();
}

// One frame of the game with the current buttons ({C, D, L, R, U} in bits 0..4) and switches
static void tetris_frame(uint32_t btn, uint32_t sw) {
    uint32_t pb = btn & ~g.prev_btn, sw_changed = sw ^ g.prev_sw;
    g.prev_btn = btn; g.prev_sw = sw;
    int left = (btn >> 2) & 1, right = (btn >> 3) & 1, down = (btn >> 1) & 1;

    if (g.state == ST_TITLE) {
        if (pb & 0x04) { if (g.start_level > 0) g.start_level--; draw_title_values(); }
        if (pb & 0x08) { if (g.start_level < 9) g.start_level++; draw_title_values(); }
        if (pb & 0x10 || pb & 0x02) { g.ghost_on = !g.ghost_on; draw_title_values(); }
        if (pb & 0x01) { g.rng ^= rdcycle() | 1; new_game(); draw_playscreen(); }
        return;
    }
    if (g.state == ST_OVER) {
        if (pb & 0x01) { g.state = ST_TITLE; draw_title(); draw_title_values(); }
        return;
    }
    g.paused = (sw >> 7) & 1;
    if (g.paused) return;

    if (g.state == ST_CLEAR) { if (--g.clear_count <= 0) finish_clear(); return; }

    // left / right with auto-repeat: one step at once, then after 10 frames every 2 frames
    int dir = (left && !right) ? -1 : (right && !left) ? 1 : 0;
    if (dir != g.das_dir) {
        g.das_dir = dir; g.das_count = 0;
        if (dir && try_move(dir, 0)) reset_lock_on_move();
    } else if (dir) {
        g.das_count++;
        if (g.das_count >= 10 && (g.das_count - 10) % 2 == 0 && try_move(dir, 0)) reset_lock_on_move();
    }
    if (pb & 0x10) try_rotate(+1);                                           // BTNU
    if (sw_changed & 1) try_rotate(-1);                                      // SW0 flipped
    if (pb & 0x01) {                                                         // BTNC: hard drop
        int n = 0;
        while (try_move(0, 1)) n++;
        g.score += (uint32_t)(2 * n);
        lock_piece();
        return;
    }

    // gravity, faster while BTND is held
    int interval = gravity[g.level];
    if (down && interval > 2) interval = 2;
    if (collides(g.piece, g.rot, g.px, g.py + 1)) {                         // resting on something: lock after a short delay
        if (++g.lock_count >= 30) { lock_piece(); return; }
    } else {
        g.lock_count = 0;
        if (++g.gravity_count >= interval) {
            g.gravity_count = 0;
            if (try_move(0, 1) && down) g.score += 1;
        }
    }
}

static void tetris_draw(void) {
    if (g.state == ST_TITLE) return;                                         // drawn when entering and changing
    if (g.paused && !g.pause_drawn) {
        g.pause_drawn = 1;
        fill_rect(FX, FY + 56, W * CELL, 30, C_BG);
        draw_text(FX + (W * CELL - text_width("PAUSED", 1)) / 2, FY + 63, "PAUSED", C_TITLE, 1);
    } else if (!g.paused && g.pause_drawn) {
        g.pause_drawn = 0;                                                   // repaint every cell the box covered
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) shown[y][x] = 255;
    }
    if (!g.paused) draw_field();
    draw_stats();
    if (g.state == ST_OVER && !g.over_drawn) { g.over_drawn = 1; draw_gameover(); }
}

static void tetris_init(void) {
    init_video();
    g.rng = 2463534242u;
    g.start_level = 0; g.ghost_on = 1;
    g.state = ST_TITLE;
    draw_title(); draw_title_values();
}

#ifndef HOST_TEST
int main(void) {
    puts_("tetris: starting\n");
    tetris_init();
    g.prev_btn = GPIO_BTN & 0x1F; g.prev_sw = GPIO_SW & 0xFF;
    uint32_t last = rdcycle(), frames = 0, started = last;
    for (;;) {
        uint32_t now = rdcycle();
        if (now - last < FRAME_CYCLES) continue;
        last += FRAME_CYCLES;
        if (now - last >= 4 * FRAME_CYCLES) last = now;                      // after a long stall do not run frames to catch up
        tetris_frame(GPIO_BTN & 0x1F, GPIO_SW & 0xFF);
        tetris_draw();
        if (++frames % 600 == 0) {                                           // every 10 s: the real frame rate
            uint32_t el = now - started; started = now;
            puts_("tetris: "); putdec((uint32_t)(600ull * CPU_HZ * 10 / (el ? el : 1))); puts_(" tenths of frames/s\n");
        }
    }
}
#endif
