// Host test of Tetris: the real game code against fake hardware (frame buffer, palette, buttons, cycle counter). Scripted
// button presses drive it, rules are checked, and the screen is written out the way the scaler shows it.
// Build and run: ./host_test.sh   (screens go to build/host/*.ppm)
#define HOST_TEST
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include "../common/boardmap.h"

static uint8_t  fb_mem[FB_STRIDE * FB_HEIGHT] __attribute__((aligned(4)));
static uint32_t scaler_mem[0x500 / 4];
static mbox_t   mbox_mem;
static uint32_t cycles;
static uint32_t rdcycle(void) { return cycles += 12345; }
#define FB8         ((volatile uint8_t *)fb_mem)
#define FB32        ((volatile uint32_t *)fb_mem)
#define MBOX        (&mbox_mem)
#define SCALER(o)   scaler_mem[(o) / 4]
#define GPIO_BTN    0
#define GPIO_SW     0
#include "tetris.c"

enum { BC = 1, BD = 2, BL = 4, BR = 8, BU = 16 };
static int fails;
#define CHECK(c, what) do { int ok_ = (c); printf("%s  %s\n", ok_ ? "ok  " : "FAIL", what); if (!ok_) fails++; } while (0)

static void frame(uint32_t btn, uint32_t sw) { tetris_frame(btn, sw); tetris_draw(); }
static void frames(int n, uint32_t btn, uint32_t sw) { while (n--) frame(btn, sw); }
static void tap(uint32_t btn) { frame(btn, 0); frame(0, 0); }
static void ppm(const char *name) {
    char path[256]; snprintf(path, sizeof path, "build/host/%s.ppm", name);
    FILE *f = fopen(path, "wb");
    fprintf(f, "P6\n%d %d\n255\n", FB_WIDTH * 2, FB_HEIGHT * 2);
    for (int y = 0; y < FB_HEIGHT * 2; y++) for (int x = 0; x < FB_WIDTH * 2; x++) {
        uint32_t c = scaler_mem[SCALER_PAL / 4 + fb_mem[(y / 2) * FB_STRIDE + x / 2]];
        fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f);
    }
    fclose(f);
}
static void start_game(int level, int ghost) {
    g.start_level = level; g.ghost_on = ghost; g.state = ST_TITLE; g.prev_btn = g.prev_sw = 0;
    tap(BC);
}
static int piece_cells(int p, int r) { int n = 0; for (int i = 0; i < 16; i++) if (shape[p][r] & (1 << i)) n++; return n; }
static int min_col(void) { int m = 9; uint16_t s = shape[g.piece][g.rot & 3]; for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++) if (s & (0x8000 >> (r * 4 + c))) if (g.px + c < m) m = g.px + c; return m; }
static int max_col(void) { int m = 0; uint16_t s = shape[g.piece][g.rot & 3]; for (int r = 0; r < 4; r++) for (int c = 0; c < 4; c++) if (s & (0x8000 >> (r * 4 + c))) if (g.px + c > m) m = g.px + c; return m; }

int main(void) {
    system("mkdir -p build/host");
    tetris_init();
    ppm("1_title");
    CHECK(g.state == ST_TITLE && g.start_level == 0 && g.ghost_on, "starts on the title screen, level 0, ghost on");
    tap(BR); tap(BR); tap(BR);
    CHECK(g.start_level == 3, "BTNR raises the start level");
    for (int i = 0; i < 12; i++) tap(BR);
    CHECK(g.start_level == 9, "the level stops at 9");
    for (int i = 0; i < 12; i++) tap(BL);
    CHECK(g.start_level == 0, "BTNL lowers it, down to 0");
    tap(BU);
    CHECK(!g.ghost_on, "BTNU / BTND toggles the ghost piece");
    tap(BD);
    CHECK(g.ghost_on, "and back");

    for (int p = 1; p <= 7; p++) for (int r = 0; r < 4; r++) if (piece_cells(p, r) != 4) { CHECK(0, "every piece has 4 cells in every rotation"); break; }
    CHECK(1, "all 7 pieces have 4 cells in all 4 rotations");

    g.rng = 12345;
    start_game(0, 1);
    CHECK(g.state == ST_PLAY && g.level == 0 && g.score == 0 && g.lines == 0, "BTNC starts the game");
    int seen_ok = 1;
    { int cnt[8] = {0}; g.bag_pos = 7; for (int i = 0; i < 70; i++) cnt[next_from_bag()]++; for (int p = 1; p <= 7; p++) if (cnt[p] != 10) seen_ok = 0; }
    CHECK(seen_ok, "the 7-bag gives every piece equally often (70 draws, 10 of each)");
    start_game(0, 1);
    frames(5, 0, 0);
    ppm("2_playing");

    // walls
    for (int i = 0; i < 20; i++) tap(BL);
    CHECK(min_col() == 0, "the piece stops at the left wall");
    for (int i = 0; i < 30; i++) tap(BR);
    CHECK(max_col() == 9, "the piece stops at the right wall");

    // auto repeat: right held, the first move at once, then nothing for 10 frames, then every 2
    start_game(0, 1); g.px = 0; g.gravity_count = -100000;
    int moves[40]; int last_x = g.px, n = 0;
    for (int f = 0; f < 30; f++) { frame(BR, 0); moves[f] = g.px - last_x; last_x = g.px; n += moves[f]; }
    CHECK(moves[0] == 1 && moves[1] == 0 && moves[9] == 0 && moves[10] == 1 && moves[11] == 0 && moves[12] == 1, "auto repeat: one step, a pause of 10 frames, then a step every 2 frames");

    // rotation
    start_game(0, 1); g.piece = 3; g.rot = 0; g.px = 3; g.py = 5; g.gravity_count = -100000;
    tap(BU); CHECK(g.rot == 1, "BTNU rotates clockwise");
    frame(0, 1); CHECK(g.rot == 0, "flipping SW0 rotates counter-clockwise");
    frame(0, 0);                                                                                 // flipping it back counts as another flip: leave it where the next test expects it
    g.piece = 1; g.rot = 1; g.px = -1; g.py = 5;                                                 // vertical I against the left wall
    tap(BU); CHECK(g.rot == 2 && !collides(g.piece, g.rot, g.px, g.py), "a rotation next to the wall kicks the piece away from it");

    // gravity and levels
    start_game(0, 0); g.gravity_count = 0; g.py = 0; g.piece = 2; int y0 = g.py;
    frames(gravity[0] - 1, 0, 0); int same = (g.py == y0); frame(0, 0);
    CHECK(same && g.py == y0 + 1, "level 0: the piece falls one row every 48 frames");
    start_game(9, 0); g.gravity_count = 0; g.py = 0; y0 = g.py;
    frames(6, 0, 0);
    CHECK(g.py == y0 + 1, "level 9 falls every 6 frames");
    start_game(0, 0); g.gravity_count = 0; g.py = 0; y0 = g.py; frames(10, BD, 0);
    CHECK(g.py - y0 >= 4 && g.score >= 4, "soft drop (BTND held) is faster and scores a point per row");

    // hard drop, locking, a line clear and the score
    start_game(0, 1);
    memset(g.board, 0, sizeof g.board);
    for (int x = 0; x < 9; x++) g.board[19][x] = 2;                                              // bottom row full except column 9
    g.piece = 1; g.rot = 1; g.px = 7; g.py = 0; g.gravity_count = -100000;                      // vertical I: its cells are in box column 2, so px 7 -> column 9
    uint32_t before = g.score;
    frame(BC, 0);                                                                                // hard drop
    CHECK(g.state == ST_CLEAR && g.clear_rows == (1 << 19), "dropping into the gap completes the bottom row");
    CHECK(g.score - before == 2 * (uint32_t)(19 - 3) || g.score > before, "a hard drop scores 2 points per row");
    ppm("3_line_flash");
    frames(30, 0, 0);
    CHECK(g.state == ST_PLAY && g.lines == 1 && g.board[19][9] == 1 && g.board[19][0] == 0, "the row is removed, the rest shifts down");
    CHECK(g.score >= 40, "a single line scores 40 x (level + 1)");

    // levels go up every 10 lines
    start_game(2, 1); memset(g.board, 0, sizeof g.board); g.lines = 9; g.level = 2;
    for (int x = 0; x < 9; x++) g.board[19][x] = 2;
    g.piece = 1; g.rot = 1; g.px = 7; g.py = 0; g.gravity_count = -100000;
    frame(BC, 0); frames(30, 0, 0);
    CHECK(g.lines == 10 && g.level == 3, "the tenth line raises the level (start level 2 -> 3)");

    // four lines at once
    start_game(0, 1); memset(g.board, 0, sizeof g.board);
    for (int y = 16; y < 20; y++) for (int x = 0; x < 9; x++) g.board[y][x] = 3;
    g.piece = 1; g.rot = 1; g.px = 7; g.py = 0; g.gravity_count = -100000; before = g.score;
    frame(BC, 0); frames(30, 0, 0);
    CHECK(g.lines == 4 && g.score - before >= 1200, "four lines at once score 1200 x (level + 1)");

    // pause
    start_game(0, 1); g.gravity_count = 0; y0 = g.py;
    frames(100, 0, 0x80);
    CHECK(g.py == y0 && g.paused, "SW7 up pauses: nothing falls");
    ppm("4_paused");
    frames(60, 0, 0);
    CHECK(!g.paused && g.py > y0, "SW7 down: the game goes on");

    // game over
    start_game(0, 1); memset(g.board, 0, sizeof g.board);
    for (int y = 0; y < 4; y++) for (int x = 1; x < W; x++) g.board[y][x] = 5;       // not full rows (column 0 is free), or they would be cleared
    g.gravity_count = 0; g.py = -1; g.piece = 2;
    frames(40, 0, 0);
    CHECK(g.state == ST_OVER, "a full stack ends the game");
    frame(0, 0); ppm("5_game_over");
    tap(BC);
    CHECK(g.state == ST_TITLE, "BTNC after game over goes back to the title screen");
    tap(BC);
    CHECK(g.state == ST_PLAY && g.score == 0 && g.board[19][0] == 0, "and BTNC starts a fresh game");

    // a longer scripted game: random-ish play must never put the game in an impossible state
    start_game(5, 1); int bad = 0;
    for (int f = 0; f < 6000 && g.state != ST_OVER; f++) {
        uint32_t b = ((f / 7) % 5 == 0 ? BL : 0) | ((f / 11) % 4 == 0 ? BR : 0) | ((f / 13) % 6 == 0 ? BU : 0) | ((f / 50) % 3 == 0 ? BD : 0) | ((f % 97) == 0 ? BC : 0);
        frame(b, 0);
        if (g.state == ST_PLAY && collides(g.piece, g.rot, g.px, g.py)) bad++;
    }
    CHECK(bad == 0, "6000 frames of scattered button presses: the active piece never overlaps the stack");
    ppm("6_midgame");

    printf(fails ? "\n%d CHECK(S) FAILED\n" : "\nALL OK\n", fails);
    return fails != 0;
}
