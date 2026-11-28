/*== BOARD GFX: SOFTWARE TILE AND SPRITE RENDERER (replaces the sokol GPU renderer) =====================================

    The game keeps the picture the way the arcade machine does: two 28x36 buffers with a tile code and a colour code for every
    8x8 tile, and up to 8 sprites. The renderer draws that into the frame buffer, which is DISPLAY_PIXELS_X x DISPLAY_PIXELS_Y
    (224x288) bytes, one byte per pixel:  byte = colour_code * 4 + pixel value (0..3).
    The scaler's palette (written in bd_load_palette) turns that into the colour: it is the arcade's own colour lookup,
    colour_code*4 + pixel -> palette -> hardware colour, already combined by gfx_decode_color_palette. No RGB conversion happens
    in the program.

    Only what changed is redrawn: tiles whose codes changed, plus the tiles under every sprite's old and new position (a sprite
    is drawn over its tiles each frame, so those tiles are drawn first). The fade between screens is done by scaling the palette.
*/
static uint8_t  bd_tile[DISPLAY_TILES_Y][DISPLAY_TILES_X];        // what is on the screen
static uint8_t  bd_color[DISPLAY_TILES_Y][DISPLAY_TILES_X];
static uint8_t  bd_dirty[DISPLAY_TILES_Y][DISPLAY_TILES_X];
static sprite_t bd_sprite[NUM_SPRITES];
static int      bd_first = 1;
static uint8_t  bd_fade_shown;

static int bd_min(int a, int b) { return a < b ? a : b; }
static int bd_max(int a, int b) { return a > b ? a : b; }

// the 128 colour entries (32 colour codes x 4); the first entry of every code is transparent for sprites and black for tiles
static void bd_load_palette(uint8_t fade) {
    uint32_t f = 255u - fade;
    for (int i = 0; i < 128; i++) {
        uint32_t c = state.gfx.color_palette[i];                    // 0xAABBGGRR as the original renderer wanted it
        uint32_t r = c & 0xFF, g = (c >> 8) & 0xFF, b = (c >> 16) & 0xFF;
        if ((i & 3) == 0) r = g = b = 0;
        r = r * f / 255; g = g * f / 255; b = b * f / 255;
        SCALER(SCALER_PAL + 4 * i) = (r << 16) | (g << 8) | b;
    }
}

static void gfx_init(void) {
    SCALER(SCALER_SRC_W) = DISPLAY_PIXELS_X;
    SCALER(SCALER_SRC_H) = DISPLAY_PIXELS_Y;
    SCALER(SCALER_SCALE) = 1;
    for (int i = 0; i < 256; i++) SCALER(SCALER_PAL + 4 * i) = 0;
    disable(&state.gfx.fadein);
    disable(&state.gfx.fadeout);
    state.gfx.fade = 0xFF;
    spr_clear();
    gfx_decode_tiles();
    gfx_decode_color_palette();
    bd_fade_shown = 0xFF;
    bd_load_palette(bd_fade_shown);
    SCALER(SCALER_CTRL) = 1;
}

static void gfx_shutdown(void) {
}

// an 8x8 tile: 8 rows of two words (4 pixels each)
static void bd_draw_tile(int tx, int ty) {
    int code = state.gfx.video_ram[ty][tx];
    uint32_t base = (uint32_t)(state.gfx.color_ram[ty][tx] & 0x1F) * 4;
    for (int row = 0; row < TILE_HEIGHT; row++) {
        const uint8_t* px = &state.gfx.tile_pixels[row][code * TILE_WIDTH];
        uint32_t w0 = (base + px[0]) | ((base + px[1]) << 8) | ((base + px[2]) << 16) | ((base + px[3]) << 24);
        uint32_t w1 = (base + px[4]) | ((base + px[5]) << 8) | ((base + px[6]) << 16) | ((base + px[7]) << 24);
        volatile uint32_t* d = &FB32[((ty * TILE_HEIGHT + row) * DISPLAY_PIXELS_X + tx * TILE_WIDTH) / 4];
        d[0] = w0;
        d[1] = w1;
    }
}

// a sprite is 16x16, pixel value 0 is transparent
static void bd_draw_sprite(const sprite_t* s) {
    if (!s->enabled) return;
    uint32_t base = (uint32_t)(s->color & 0x1F) * 4;
    for (int sy = 0; sy < SPRITE_HEIGHT; sy++) {
        int y = s->pos.y + sy;
        if (y < 0 || y >= DISPLAY_PIXELS_Y) continue;
        const uint8_t* src = &state.gfx.tile_pixels[TILE_HEIGHT + (s->flipy ? SPRITE_HEIGHT - 1 - sy : sy)][s->tile * SPRITE_WIDTH];
        for (int sx = 0; sx < SPRITE_WIDTH; sx++) {
            int x = s->pos.x + sx;
            if (x < 0 || x >= DISPLAY_PIXELS_X) continue;
            uint8_t p = src[s->flipx ? SPRITE_WIDTH - 1 - sx : sx];
            if (p) FB8[y * DISPLAY_PIXELS_X + x] = (uint8_t)(base + p);
        }
    }
}

// mark the tiles under a sprite
static void bd_mark_sprite(const sprite_t* s) {
    if (!s->enabled) return;
    int x0 = s->pos.x, y0 = s->pos.y, x1 = x0 + SPRITE_WIDTH - 1, y1 = y0 + SPRITE_HEIGHT - 1;
    if (x1 < 0 || y1 < 0 || x0 >= DISPLAY_PIXELS_X || y0 >= DISPLAY_PIXELS_Y) return;
    int tx0 = bd_max(x0, 0) / TILE_WIDTH, tx1 = bd_min(x1, DISPLAY_PIXELS_X - 1) / TILE_WIDTH;
    int ty0 = bd_max(y0, 0) / TILE_HEIGHT, ty1 = bd_min(y1, DISPLAY_PIXELS_Y - 1) / TILE_HEIGHT;
    for (int ty = ty0; ty <= ty1; ty++) for (int tx = tx0; tx <= tx1; tx++) bd_dirty[ty][tx] = 1;
}

static void gfx_draw(void) {
    gfx_fade();
    if (state.gfx.fade != bd_fade_shown) {
        bd_fade_shown = state.gfx.fade;
        bd_load_palette(bd_fade_shown);
    }
    for (int ty = 0; ty < DISPLAY_TILES_Y; ty++) {
        for (int tx = 0; tx < DISPLAY_TILES_X; tx++) {
            uint8_t code = state.gfx.video_ram[ty][tx], color = state.gfx.color_ram[ty][tx] & 0x1F;
            if (bd_first || code != bd_tile[ty][tx] || color != bd_color[ty][tx]) {
                bd_tile[ty][tx] = code;
                bd_color[ty][tx] = color;
                bd_dirty[ty][tx] = 1;
            }
        }
    }
    bd_first = 0;
    for (int i = 0; i < NUM_SPRITES; i++) {
        bd_mark_sprite(&bd_sprite[i]);                              // where it was
        bd_mark_sprite(&state.gfx.sprite[i]);                       // where it is
    }
    for (int ty = 0; ty < DISPLAY_TILES_Y; ty++) {
        for (int tx = 0; tx < DISPLAY_TILES_X; tx++) {
            if (bd_dirty[ty][tx]) {
                bd_dirty[ty][tx] = 0;
                bd_draw_tile(tx, ty);
            }
        }
    }
    for (int i = 0; i < NUM_SPRITES; i++) {
        bd_draw_sprite(&state.gfx.sprite[i]);
        bd_sprite[i] = state.gfx.sprite[i];
    }
}

