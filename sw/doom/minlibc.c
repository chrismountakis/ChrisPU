// Minimal libc for the bare-metal Doom build: rv32im only (no C extension), no floating point.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <stdint.h>
#include <errno.h>

#include "../common/boardmap.h"

extern char wad_start[], wad_end[];
extern char end[], _heap_limit[];

// ---- console: a ring buffer in DDR that the ARM prints. Drops characters when it is full ----
static void console_putc(int c) {
    mbox_t *m = (mbox_t *)MBOX_BASE;
    unsigned h = m->head;
    if (h - m->tail >= sizeof m->buf) return;
    m->buf[h % sizeof m->buf] = (unsigned char)c;
    m->head = h + 1;
}
static void console_write(const char *s, size_t n) { while (n--) console_putc(*s++); }

// ---- memory and strings ----
void *memcpy(void *d, const void *s, size_t n) {
    char *dc = d; const char *sc = s;
    if (((uintptr_t)d | (uintptr_t)s) % 4 == 0) {
        uint32_t *dw = d; const uint32_t *sw = s;
        for (; n >= 4; n -= 4) *dw++ = *sw++;
        dc = (char *)dw; sc = (const char *)sw;
    }
    while (n--) *dc++ = *sc++;
    return d;
}
void *memmove(void *d, const void *s, size_t n) {
    char *dc = d; const char *sc = s;
    if (dc <= sc || dc >= sc + n) return memcpy(d, s, n);
    while (n--) dc[n] = sc[n];
    return d;
}
void *memset(void *d, int c, size_t n) {
    char *dc = d;
    uint32_t w = (uint8_t)c * 0x01010101u;
    if ((uintptr_t)d % 4 == 0) {
        uint32_t *dw = d;
        for (; n >= 4; n -= 4) *dw++ = w;
        dc = (char *)dw;
    }
    while (n--) *dc++ = c;
    return d;
}
int memcmp(const void *a, const void *b, size_t n) {
    const uint8_t *x = a, *y = b;
    for (; n; n--, x++, y++) if (*x != *y) return *x - *y;
    return 0;
}
size_t strlen(const char *s) { const char *p = s; while (*p) p++; return p - s; }
char *strcpy(char *d, const char *s) { char *r = d; while ((*d++ = *s++)) ; return r; }
char *strncpy(char *d, const char *s, size_t n) {
    size_t i = 0;
    for (; i < n && s[i]; i++) d[i] = s[i];
    for (; i < n; i++) d[i] = 0;
    return d;
}
char *strcat(char *d, const char *s) { strcpy(d + strlen(d), s); return d; }
char *strncat(char *d, const char *s, size_t n) {
    char *e = d + strlen(d);
    while (n-- && *s) *e++ = *s++;
    *e = 0;
    return d;
}
int strcmp(const char *a, const char *b) {
    while (*a && *a == *b) { a++; b++; }
    return (uint8_t)*a - (uint8_t)*b;
}
int strncmp(const char *a, const char *b, size_t n) {
    for (; n; n--, a++, b++) {
        if (*a != *b) return (uint8_t)*a - (uint8_t)*b;
        if (!*a) return 0;
    }
    return 0;
}
int toupper(int c) { return (c >= 'a' && c <= 'z') ? c - 32 : c; }
int tolower(int c) { return (c >= 'A' && c <= 'Z') ? c + 32 : c; }
int isspace(int c) { return c == ' ' || (c >= 9 && c <= 13); }
int isdigit(int c) { return c >= '0' && c <= '9'; }
int isupper(int c) { return c >= 'A' && c <= 'Z'; }
int islower(int c) { return c >= 'a' && c <= 'z'; }
int isalpha(int c) { return isupper(c) || islower(c); }
int isalnum(int c) { return isalpha(c) || isdigit(c); }
int isprint(int c) { return c >= 32 && c < 127; }
int isxdigit(int c) { return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }
int strcasecmp(const char *a, const char *b) {
    while (*a && tolower(*a) == tolower(*b)) { a++; b++; }
    return tolower((uint8_t)*a) - tolower((uint8_t)*b);
}
int strncasecmp(const char *a, const char *b, size_t n) {
    for (; n; n--, a++, b++) {
        if (tolower(*a) != tolower(*b)) return tolower((uint8_t)*a) - tolower((uint8_t)*b);
        if (!*a) return 0;
    }
    return 0;
}
char *strchr(const char *s, int c) {
    for (;; s++) { if (*s == (char)c) return (char *)s; if (!*s) return 0; }
}
char *strrchr(const char *s, int c) {
    const char *r = 0;
    for (;; s++) { if (*s == (char)c) r = s; if (!*s) return (char *)r; }
}
char *strstr(const char *h, const char *n) {
    size_t l = strlen(n);
    for (; *h; h++) if (!strncmp(h, n, l)) return (char *)h;
    return l ? 0 : (char *)h;
}

// ---- heap: bump allocator, free is a no-op (Doom takes one big block from the zone allocator) ----
static char *brk_p;
void *malloc(size_t n) {
    if (!brk_p) brk_p = end;
    n = (n + 15) & ~15u;
    char *p = brk_p + 16;
    if (p + n > _heap_limit) return 0;
    *(size_t *)(p - 16) = n;
    brk_p = p + n;
    return p;
}
void free(void *p) {}
void *calloc(size_t n, size_t sz) { void *p = malloc(n * sz); if (p) memset(p, 0, n * sz); return p; }
void *realloc(void *p, size_t n) {
    if (!p) return malloc(n);
    size_t old = *(size_t *)((char *)p - 16);
    if (n <= old) return p;
    void *q = malloc(n);
    if (q) memcpy(q, p, old);
    return q;
}
char *strdup(const char *s) { size_t n = strlen(s) + 1; char *p = malloc(n); if (p) memcpy(p, s, n); return p; }
void exit(int code) { for (;;) ; }
void abort(void) { for (;;) ; }
int abs(int x) { return x < 0 ? -x : x; }
long labs(long x) { return x < 0 ? -x : x; }
int atoi(const char *s) {
    int sign = 1, v = 0;
    while (isspace(*s)) s++;
    if (*s == '-') { sign = -1; s++; } else if (*s == '+') s++;
    while (isdigit(*s)) v = v * 10 + (*s++ - '0');
    return sign * v;
}
double atof(const char *s) { return atoi(s); }
int system(const char *cmd) { return -1; }
char *getenv(const char *name) { return 0; }
static uint32_t rnd = 1;
int rand(void) { rnd = rnd * 1103515245u + 12345u; return (rnd >> 16) & 0x7fff; }
void srand(unsigned s) { rnd = s; }
void qsort(void *base, size_t n, size_t sz, int (*cmp)(const void *, const void *)) {
    char *b = base, tmp[64];
    for (size_t i = 1; i < n; i++)          // insertion sort, Doom sorts short arrays only
        for (size_t j = i; j > 0 && cmp(b + (j - 1) * sz, b + j * sz) > 0; j--) {
            memcpy(tmp, b + (j - 1) * sz, sz);
            memcpy(b + (j - 1) * sz, b + j * sz, sz);
            memcpy(b + j * sz, tmp, sz);
        }
}
static int errno_v;
int *__errno(void) { return &errno_v; }

// ---- stdio: the only readable file is the embedded WAD ----
struct MFILE { int is_wad; long pos; };
static FILE f_in, f_out, f_err, f_wad = { 1, 0 };
FILE *stdin = &f_in, *stdout = &f_out, *stderr = &f_err;
FILE *fopen(const char *name, const char *mode) {
    if (mode[0] == 'r' && strcasecmp(name + (strlen(name) >= 9 ? strlen(name) - 9 : 0), "doom1.wad") == 0) { f_wad.pos = 0; return &f_wad; }
    return 0;
}
int fclose(FILE *f) { return 0; }
size_t fread(void *buf, size_t sz, size_t n, FILE *f) {
    if (!f->is_wad || !sz) return 0;
    long left = (wad_end - wad_start) - f->pos;
    size_t cnt = n;
    if ((long)(cnt * sz) > left) cnt = left / sz;
    memcpy(buf, wad_start + f->pos, cnt * sz);
    f->pos += cnt * sz;
    return cnt;
}
size_t fwrite(const void *buf, size_t sz, size_t n, FILE *f) { if (f == stdout || f == stderr) console_write(buf, sz * n); return n; }
int fseek(FILE *f, long off, int whence) {
    long size = wad_end - wad_start;
    f->pos = whence == SEEK_SET ? off : whence == SEEK_CUR ? f->pos + off : size + off;
    return 0;
}
long ftell(FILE *f) { return f->pos; }
int fflush(FILE *f) { return 0; }
int fputs(const char *s, FILE *f) { if (f == stdout || f == stderr) console_write(s, strlen(s)); return 0; }
int fputc(int c, FILE *f) { if (f == stdout || f == stderr) console_putc(c); return c; }
int puts(const char *s) { console_write(s, strlen(s)); console_putc('\n'); return 0; }
int putchar(int c) { console_putc(c); return c; }
int remove(const char *n) { return -1; }
int rename(const char *a, const char *b) { return -1; }
int sscanf(const char *s, const char *fmt, ...) { return 0; }

// ---- printf family: %d %i %u %x %X %c %s %p, width, 0 and - flags, precision on %s, l/z modifiers ----
static char *put_num(char *o, char *end_, uint32_t v, int base, int neg, int width, int zero, int left, int upper) {
    char tmp[12]; int n = 0;
    do { int d = v % base; tmp[n++] = d < 10 ? '0' + d : (upper ? 'A' : 'a') + d - 10; v /= base; } while (v);
    int len = n + neg, pad = width > len ? width - len : 0;
    if (!left && !zero) while (pad--) { if (o < end_) *o = ' '; o++; }
    if (neg) { if (o < end_) *o = '-'; o++; }
    if (!left && zero) while (pad--) { if (o < end_) *o = '0'; o++; }
    while (n--) { if (o < end_) *o = tmp[n]; o++; }
    if (left) while (pad--) { if (o < end_) *o = ' '; o++; }
    return o;
}
int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap) {
    char *o = buf, *end_ = size ? buf + size - 1 : buf;
    for (; *fmt; fmt++) {
        if (*fmt != '%') { if (o < end_) *o = *fmt; o++; continue; }
        int left = 0, zero = 0, width = 0, prec = -1;
        for (fmt++; *fmt == '-' || *fmt == '0'; fmt++) { if (*fmt == '-') left = 1; else zero = 1; }
        if (*fmt == '*') { width = va_arg(ap, int); fmt++; } else while (isdigit(*fmt)) width = width * 10 + *fmt++ - '0';
        if (*fmt == '.') { fmt++; prec = 0; if (*fmt == '*') { prec = va_arg(ap, int); fmt++; } else while (isdigit(*fmt)) prec = prec * 10 + *fmt++ - '0'; }
        while (*fmt == 'l' || *fmt == 'z' || *fmt == 'h') fmt++;
        if (prec >= 0 && *fmt != 's') { width = prec; zero = 1; }     // integer precision = minimum digits
        switch (*fmt) {
        case 'd': case 'i': { int v = va_arg(ap, int); o = put_num(o, end_, v < 0 ? -(uint32_t)v : v, 10, v < 0, width, zero, left, 0); break; }
        case 'u': o = put_num(o, end_, va_arg(ap, unsigned), 10, 0, width, zero, left, 0); break;
        case 'x': o = put_num(o, end_, va_arg(ap, unsigned), 16, 0, width, zero, left, 0); break;
        case 'X': o = put_num(o, end_, va_arg(ap, unsigned), 16, 0, width, zero, left, 1); break;
        case 'p': o = put_num(o, end_, va_arg(ap, unsigned), 16, 0, 8, 1, 0, 0); break;
        case 'c': if (o < end_) *o = va_arg(ap, int); o++; break;
        case 's': {
            const char *s = va_arg(ap, const char *); if (!s) s = "(null)";
            int len = strlen(s); if (prec >= 0 && len > prec) len = prec;
            int pad = width > len ? width - len : 0;
            if (!left) while (pad--) { if (o < end_) *o = ' '; o++; }
            for (int i = 0; i < len; i++) { if (o < end_) *o = s[i]; o++; }
            if (left) while (pad--) { if (o < end_) *o = ' '; o++; }
            break; }
        case '%': if (o < end_) *o = '%'; o++; break;
        default: break;
        }
    }
    if (size) *(o < end_ ? o : end_) = 0;
    return o - buf;
}
int vsprintf(char *buf, const char *fmt, va_list ap) { return vsnprintf(buf, 1 << 30, fmt, ap); }
int snprintf(char *buf, size_t n, const char *fmt, ...) { va_list ap; va_start(ap, fmt); int r = vsnprintf(buf, n, fmt, ap); va_end(ap); return r; }
int sprintf(char *buf, const char *fmt, ...) { va_list ap; va_start(ap, fmt); int r = vsnprintf(buf, 1 << 30, fmt, ap); va_end(ap); return r; }
int vfprintf(FILE *f, const char *fmt, va_list ap) {
    char tmp[256];
    int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    if (f == stdout || f == stderr) console_write(tmp, n < (int)sizeof tmp ? n : (int)sizeof tmp - 1);
    return n;
}
int fprintf(FILE *f, const char *fmt, ...) { va_list ap; va_start(ap, fmt); int r = vfprintf(f, fmt, ap); va_end(ap); return r; }
int printf(const char *fmt, ...) { va_list ap; va_start(ap, fmt); int r = vfprintf(stdout, fmt, ap); va_end(ap); return r; }
int mkdir(const char *p, unsigned m) { return -1; }
