// Replaces the sokol headers and the C library headers the original pacman.c includes (the board has no C library), and
// holds the hardware access macros of the board (the host test defines its own versions of these before including).
#ifndef BOARD_SHIM_H
#define BOARD_SHIM_H
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include "../common/boardmap.h"

#define assert(x) ((void)0)

#ifdef HOST_TEST
#include <string.h>
#include <stdlib.h>
#else
void *memset(void *d, int c, size_t n);
void *memcpy(void *d, const void *s, size_t n);
static inline int abs(int v) { return v < 0 ? -v : v; }

#define REG(a)      (*(volatile uint32_t *)(a))
#define FB8         ((volatile uint8_t *)FB_BASE)
#define FB32        ((volatile uint32_t *)FB_BASE)
#define MBOX        ((mbox_t *)MBOX_BASE)
#define SCALER(o)   REG(SCALER_BASE + (o))
#define GPIO_BTN    REG(GPIO_IN_BASE)
#define GPIO_SW     REG(GPIO_IN_BASE + 8)
static inline uint32_t rdcycle(void) { uint32_t c; __asm__ volatile ("rdcycle %0" : "=r"(c)); return c; }
#endif

#endif
