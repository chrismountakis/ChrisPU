#include <stdint.h>
#include <string.h>
#include "hw.h"
#include "loader.h"
#include "ff.h"
#include "xil_printf.h"
#include "xtime_l.h"

#define MAX_ENTRIES LAUNCH_MAX_ENTRIES
#define MAX_IMAGES  4
#define PATH_LEN    64
#define LINE_LEN    160
#define CHUNK       (256u * 1024u)          // a progress mark per chunk

typedef struct { char path[PATH_LEN]; uint32_t addr; } image_t;
typedef struct { char name[LAUNCH_NAME_LEN]; int n_images; image_t img[MAX_IMAGES]; uint16_t vw, vh; } entry_t;   // vw, vh = 0: the default frame

static FATFS fs;
static entry_t entries[MAX_ENTRIES];
static int n_entries;
static char bit_path[PATH_LEN];
static image_t menu_img;
static uint32_t last_size;

// ---------------------------------------------------------------------------------------------------------------
int loader_mount(void) {
    FRESULT r = f_mount(&fs, "0:", 1);              // 1 = mount now: reads the boot sector, so a missing card shows up here
    if (r != FR_OK) { xil_printf("[fw] SD mount failed (FatFs error %d)\r\n", r); return LERR_MOUNT; }
    xil_printf("[fw] SD card mounted (FAT type %d)\r\n", fs.fs_type);
    return LERR_NONE;
}

// ---------------------------------------------------------------------------------------------------------------
// Reading a file into DDR
int loader_load_file(const char *path, uint32_t addr, uint32_t lo, uint32_t hi, uint32_t *size_out) {
    char full[PATH_LEN + 4] = "0:/";
    while (*path == '/') path++;
    strncpy(full + 3, path, PATH_LEN);
    full[sizeof full - 1] = 0;

    FIL f;
    FRESULT r = f_open(&f, full, FA_READ);
    if (r != FR_OK) { xil_printf("[fw] cannot open %s (FatFs error %d)\r\n", full, r); return LERR_OPEN; }
    uint32_t size = (uint32_t)f_size(&f);
    if (addr < lo || addr > hi || size > hi - addr) {
        xil_printf("[fw] %s: %u bytes at 0x%08x do not fit in 0x%08x..0x%08x\r\n", full, size, addr, lo, hi);
        f_close(&f);
        return LERR_RANGE;
    }

    XTime t0, t1;
    XTime_GetTime(&t0);
    uint32_t done = 0;
    while (done < size) {
        uint32_t n = size - done < CHUNK ? size - done : CHUNK;
        UINT br = 0;
        r = f_read(&f, (void *)(addr + done), n, &br);
        if (r != FR_OK || br != n) {
            xil_printf("\r\n[fw] read error in %s at %u (FatFs error %d)\r\n", full, done, r);
            f_close(&f);
            return LERR_READ;
        }
        done += br;
    }
    f_close(&f);
    XTime_GetTime(&t1);
    uint32_t ms = (uint32_t)(((t1 - t0) * 1000ull) / COUNTS_PER_SECOND);
    xil_printf("[fw] loaded %s: %u bytes to 0x%08x in %u ms\r\n", full, size, addr, ms);
    last_size = size;
    if (size_out) *size_out = size;
    return LERR_NONE;
}

uint32_t loader_last_size(void) { return last_size; }

int loader_load_bitstream(uint32_t *size) {
    if (!bit_path[0]) { xil_printf("[fw] boot.cfg has no bitstream line\r\n"); return LERR_MANIFEST; }
    return loader_load_file(bit_path, BIT_STAGE, BIT_STAGE, 0x0F000000u, size);
}

static int load_image(const image_t *im) {
    return loader_load_file(im->path, im->addr, CORE_BASE, CORE_BASE + CORE_SIZE, 0);
}

int loader_load_menu(void) {
    if (!menu_img.path[0]) { xil_printf("[fw] boot.cfg has no menu line\r\n"); return LERR_MANIFEST; }
    return load_image(&menu_img);
}

int loader_load_entry(int i) {
    if (i < 0 || i >= n_entries) return LERR_NOENTRY;
    xil_printf("[fw] loading entry %d: %s\r\n", i, entries[i].name);
    for (int k = 0; k < entries[i].n_images; k++) {
        int e = load_image(&entries[i].img[k]);
        if (e) return e;
    }
    return LERR_NONE;
}

// ---------------------------------------------------------------------------------------------------------------
// The manifest, line by line. Format (see sdcard/README.txt):
//   # comment
//   bitstream = system_wrapper.bit.bin
//   menu      = menu/menu.bin @ 0x10000000
//   [doom]                              starts an entry, the text in the brackets is its default name
//   name  = Doom
//   image = games/doom.bin @ 0x10000000  (up to 4 images per entry)
//   video = 224x288                      optional: the frame buffer size of this entry (default 320x200)
static char *trim(char *s) {
    while (*s == ' ' || *s == '\t') s++;
    char *e = s + strlen(s);
    while (e > s && (e[-1] == ' ' || e[-1] == '\t' || e[-1] == '\r' || e[-1] == '\n')) *--e = 0;
    return s;
}

static int parse_u32(const char *s, uint32_t *v) {
    uint32_t r = 0; int base = 10, any = 0;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) { base = 16; s += 2; }
    for (; *s; s++) {
        int d;
        if (*s >= '0' && *s <= '9') d = *s - '0';
        else if (base == 16 && *s >= 'a' && *s <= 'f') d = *s - 'a' + 10;
        else if (base == 16 && *s >= 'A' && *s <= 'F') d = *s - 'A' + 10;
        else return -1;
        r = r * base + d; any = 1;
    }
    if (!any) return -1;
    *v = r;
    return 0;
}

// "WxH": the width must be a multiple of 4 (the programs write words), at most 1024 pixels wide and 480 lines
static int parse_video(const char *s, uint16_t *w, uint16_t *h) {
    uint32_t a = 0, b = 0;
    int digits = 0;
    for (; *s >= '0' && *s <= '9'; s++, digits++) a = a * 10 + (uint32_t)(*s - '0');
    if (!digits || (*s != 'x' && *s != 'X')) return -1;
    s++; digits = 0;
    for (; *s >= '0' && *s <= '9'; s++, digits++) b = b * 10 + (uint32_t)(*s - '0');
    if (!digits || *s) return -1;
    if (a < 64 || a > 1024 || (a & 3) || b < 64 || b > 480) return -1;
    *w = (uint16_t)a; *h = (uint16_t)b;
    return 0;
}

// "path @ address"
static int parse_image(char *val, image_t *im) {
    char *at = strrchr(val, '@');
    if (!at) return -1;
    *at = 0;
    char *path = trim(val), *addr = trim(at + 1);
    if (!*path || strlen(path) >= PATH_LEN || parse_u32(addr, &im->addr)) return -1;
    strcpy(im->path, path);
    return 0;
}

int loader_manifest(const char *path) {
    char full[PATH_LEN + 4] = "0:/";
    strncpy(full + 3, path, PATH_LEN);
    full[sizeof full - 1] = 0;
    FIL f;
    FRESULT r = f_open(&f, full, FA_READ);
    if (r != FR_OK) { xil_printf("[fw] cannot open %s (FatFs error %d)\r\n", full, r); return LERR_OPEN; }

    n_entries = 0; bit_path[0] = 0; menu_img.path[0] = 0;
    char line[LINE_LEN];
    int lineno = 0, bad = 0;
    entry_t *cur = 0;
    while (f_gets(line, sizeof line, &f)) {
        lineno++;
        char *s = trim(line);
        if (!*s || *s == '#') continue;
        if (*s == '[') {
            char *close = strchr(s, ']');
            if (!close || n_entries >= MAX_ENTRIES) { bad = lineno; break; }
            *close = 0;
            cur = &entries[n_entries++];
            memset(cur, 0, sizeof *cur);
            strncpy(cur->name, trim(s + 1), LAUNCH_NAME_LEN - 1);
            continue;
        }
        char *eq = strchr(s, '=');
        if (!eq) { bad = lineno; break; }
        *eq = 0;
        char *key = trim(s), *val = trim(eq + 1);
        if (!cur && !strcmp(key, "bitstream")) {
            if (strlen(val) >= PATH_LEN) { bad = lineno; break; }
            strcpy(bit_path, val);
        } else if (!cur && !strcmp(key, "menu")) {
            if (parse_image(val, &menu_img)) { bad = lineno; break; }
        } else if (cur && !strcmp(key, "name")) {
            strncpy(cur->name, val, LAUNCH_NAME_LEN - 1);
        } else if (cur && !strcmp(key, "video")) {
            if (parse_video(val, &cur->vw, &cur->vh)) { bad = lineno; break; }
        } else if (cur && !strcmp(key, "image")) {
            if (cur->n_images >= MAX_IMAGES || parse_image(val, &cur->img[cur->n_images])) { bad = lineno; break; }
            cur->n_images++;
        } else { bad = lineno; break; }
    }
    f_close(&f);
    if (bad) { xil_printf("[fw] %s: syntax error in line %d\r\n", full, bad); return LERR_MANIFEST; }
    for (int i = 0; i < n_entries; i++)
        if (!entries[i].n_images) { xil_printf("[fw] %s: entry \"%s\" has no image\r\n", full, entries[i].name); return LERR_MANIFEST; }
    xil_printf("[fw] %s: %d entries\r\n", full, n_entries);
    for (int i = 0; i < n_entries; i++) {
        xil_printf("[fw]   %d: %s (%d image%s", i, entries[i].name, entries[i].n_images, entries[i].n_images == 1 ? "" : "s");
        if (entries[i].vw) xil_printf(", video %ux%u", entries[i].vw, entries[i].vh);
        xil_printf(")\r\n");
    }
    return LERR_NONE;
}

int loader_entry_count(void) { return n_entries; }
const char *loader_entry_name(int i) { return (i >= 0 && i < n_entries) ? entries[i].name : ""; }

void loader_entry_video(int i, uint32_t *width, uint32_t *height) {
    *width = FB_WIDTH; *height = FB_HEIGHT;
    if (i >= 0 && i < n_entries && entries[i].vw) { *width = entries[i].vw; *height = entries[i].vh; }
}

// ---------------------------------------------------------------------------------------------------------------
// The menu reads the names from the launch block, so it needs no knowledge of the card
void loader_publish_table(void) {
    launch_t *L = (launch_t *)LAUNCH_BASE;
    L->count = (unsigned)n_entries;
    for (int i = 0; i < n_entries; i++) {
        for (int k = 0; k < LAUNCH_NAME_LEN; k++) L->name[i][k] = entries[i].name[k];
        L->name[i][LAUNCH_NAME_LEN - 1] = 0;
    }
    L->magic = LAUNCH_MAGIC;                         // last: the table is complete
}
