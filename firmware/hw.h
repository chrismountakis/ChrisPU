// Register access and the PS peripherals that our own code (not a Xilinx driver) touches.
// UART, SD, I2C and the file system are handled by the drivers in vendor/, with the addresses in vendor/shim/xparameters.h.
#ifndef HW_H
#define HW_H
#include <stdint.h>
#include "../software/common/boardmap.h"

#define R32(a)      (*(volatile uint32_t *)(a))
#define R8(a)       (*(volatile uint8_t *)(a))

#ifndef UART_BAUD
#define UART_BAUD   230400           // the Xilinx UART driver computes the dividers for any rate, see plat_uart_init
#endif

// ---- device configuration (PCAP), the way the PL gets its bitstream ----
#define DCFG_BASE   0xF8007000u
#define DCFG_CTRL   0x00
#define DCFG_INT_STS 0x0C
#define DCFG_STATUS 0x14
#define DCFG_DMA_SRC  0x18
#define DCFG_DMA_DEST 0x1C
#define DCFG_DMA_SRC_LEN  0x20
#define DCFG_DMA_DEST_LEN 0x24
#define DCFG_UNLOCK 0x34
#define DCFG_MCTRL  0x80
#define SLCR_LOCK   0xF8000004u
#define SLCR_UNLOCK 0xF8000008u
#define SLCR_LVL_SHFTR_EN 0xF8000900u

// ---- PS GPIO bank 1 (MIO 32..53), read only data register. The two PS push buttons of the ZedBoard are MIO 50 and 51
#define PS_GPIO_DATA1_RO  0xE000A064u
#define PS_BTN_MASK       ((1u << (50 - 32)) | (1u << (51 - 32)))

#endif
