// Host protocol: 0xC5 cmd len32 addr32 [data crc32], little endian. Replies: 'K' (ok) or 'E' code
//   0 ping   1 write data to DDR   2 load the bitstream at addr   3 start   4 read from DDR   5 poke32 (len = value)
//   6 peek32 (replies K + 4 bytes)   7 read an ADV7511 register   8 write an ADV7511 register
#include <stdint.h>
#include "hw.h"
#include "hostcmd.h"
#include "platform.h"
#include "xil_printf.h"

#define MAGIC 0xC5                       // first byte of every host command (also what console_loop in main.c waits for)

// ---------------------------------------------------------------------------------------------------------------
// CRC-32 (the one in zlib), a table in RAM
static uint32_t crc_tab[256];
void crc_init(void) {
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) c = (c & 1) ? (c >> 1) ^ 0xEDB88320u : c >> 1;
        crc_tab[i] = c;
    }
}
static inline uint32_t crc_step(uint32_t crc, uint8_t b) { return crc_tab[(crc ^ b) & 0xff] ^ (crc >> 8); }

// ---------------------------------------------------------------------------------------------------------------
enum { C_PING, C_WRITE, C_PCAP, C_START, C_READ, C_POKE, C_PEEK, C_ADVR, C_ADVW };
enum { E_CRC = 1, E_ADDR = 2, E_PCAP = 3, E_CMD = 4 };

static uint32_t get32(void) { uint32_t v = 0; for (int i = 0; i < 4; i++) v |= (uint32_t)plat_getc() << (8 * i); return v; }
static void put32(uint32_t v) { for (int i = 0; i < 4; i++) plat_putc(v >> (8 * i)); }
static void reply_err(int code) { plat_putc('E'); plat_putc(code); }
static int addr_ok(uint32_t a, uint32_t n) { return a >= 0x00100000u && n <= 0x20000000u && a + n <= 0x20000000u && a + n >= a; }

static void cmd_write(uint32_t addr, uint32_t len) {
    if (!addr_ok(addr, len) || (addr & 3)) { reply_err(E_ADDR); return; }
    uint32_t crc = 0xFFFFFFFF;
    volatile uint32_t *p = (volatile uint32_t *)addr;
    uint32_t n = len;
    while (n >= 4) {
        uint32_t w = 0;
        for (int i = 0; i < 4; i++) { uint8_t b = plat_getc(); crc = crc_step(crc, b); w |= (uint32_t)b << (8 * i); }
        *p++ = w; n -= 4;
    }
    volatile uint8_t *q = (volatile uint8_t *)p;
    while (n--) { uint8_t b = plat_getc(); crc = crc_step(crc, b); *q++ = b; }
    if (~crc != get32()) { reply_err(E_CRC); return; }
    plat_putc('K');
}

static void cmd_read(uint32_t addr, uint32_t len) {
    if (!addr_ok(addr, len)) { reply_err(E_ADDR); return; }
    plat_putc('K');
    uint32_t crc = 0xFFFFFFFF;
    for (uint32_t i = 0; i < len; i++) { uint8_t b = R8(addr + i); crc = crc_step(crc, b); plat_putc(b); }
    put32(~crc);
}

void host_command_loop(void (*start)(void)) {
    for (;;) {
        if (plat_getc() != MAGIC) continue;
        int cmd = plat_getc();
        uint32_t len = get32(), addr = get32();
        switch (cmd) {
        case C_PING:  plat_putc('K'); break;
        case C_WRITE: cmd_write(addr, len); break;
        case C_READ:  cmd_read(addr, len); break;
        case C_PCAP:
            if (!addr_ok(addr, len) || (addr & 3) || (len & 3)) { reply_err(E_ADDR); break; }
            if (plat_bitstream_load(addr, len)) { reply_err(E_PCAP); break; }
            plat_putc('K');
            break;
        case C_START:
            plat_putc('K');
            start();
            break;
        case C_POKE: R32(addr) = len; plat_putc('K'); break;
        case C_PEEK: plat_putc('K'); put32(R32(addr)); break;
        case C_ADVR: { uint8_t v = 0; plat_i2c_init(); if (adv_r((uint8_t)addr, &v)) { reply_err(E_CMD); break; } plat_putc('K'); plat_putc(v); break; }
        case C_ADVW: plat_i2c_init(); if (adv_w((uint8_t)addr, (uint8_t)len)) { reply_err(E_CMD); break; } plat_putc('K'); break;
        default: reply_err(E_CMD);
        }
    }
}
