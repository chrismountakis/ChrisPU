// The firmware runs with the ARM data cache, L2 and MMU off (start.S), so the cache maintenance calls of the Xilinx
// drivers have nothing to do. Do not use this header if the data cache is ever switched on.
#ifndef XIL_CACHE_H
#define XIL_CACHE_H
#include "xil_types.h"

static inline void Xil_DCacheEnable(void) {}
static inline void Xil_DCacheDisable(void) {}
static inline void Xil_DCacheInvalidate(void) {}
static inline void Xil_DCacheInvalidateRange(INTPTR adr, u32 len) { (void)adr; (void)len; }
static inline void Xil_DCacheFlush(void) {}
static inline void Xil_DCacheFlushRange(INTPTR adr, u32 len) { (void)adr; (void)len; }
static inline void Xil_ICacheEnable(void) {}
static inline void Xil_ICacheDisable(void) {}
static inline void Xil_ICacheInvalidate(void) {}
static inline void Xil_ICacheInvalidateRange(INTPTR adr, u32 len) { (void)adr; (void)len; }
static inline void Xil_L2CacheEnable(void) {}
static inline void Xil_L2CacheDisable(void) {}
static inline void Xil_L2CacheInvalidate(void) {}
static inline void Xil_L2CacheFlush(void) {}

#endif
