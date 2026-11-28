#include <stdint.h>
#include "hw.h"
#include "platform.h"
#include "xparameters.h"
#include "xil_printf.h"
#include "xuartps.h"
#include "xiicps.h"
#include "xstatus.h"
#include "sleep.h"
#include "ps7_init.h"

// ---------------------------------------------------------------------------------------------------------------
// UART: the Xilinx driver sets the baud rate and the data format; bytes go through its polled hardware functions.
static XUartPs uart;
static u32 uart_base = XPAR_XUARTPS_0_BASEADDR;            // valid before plat_uart_init, so early output works

void plat_uart_init(void) {
    XUartPs_Config *cfg = XUartPs_LookupConfig(XPAR_XUARTPS_0_DEVICE_ID);
    if (!cfg) return;
    uart_base = cfg->BaseAddress;
    if (XUartPs_CfgInitialize(&uart, cfg, cfg->BaseAddress) != XST_SUCCESS) return;
    XUartPs_SetBaudRate(&uart, UART_BAUD);
}
void plat_putc(int c)   { XUartPs_SendByte(uart_base, (u8)c); }
int  plat_getc(void)    { return XUartPs_RecvByte(uart_base); }
int  plat_rx_ready(void){ return XUartPs_IsReceiveData(uart_base); }
int  plat_rx_byte(void) { return XUartPs_ReadReg(uart_base, XUARTPS_FIFO_OFFSET) & 0xff; }

// xil_printf sends every character through outbyte(); the Vitis BSP generates it, here it is this one line
#ifdef SD_SELFTEST
// QEMU test build: the text is also kept in DDR (SELFTEST_LOG), because the emulated UART delivers nothing to the host;
// a QEMU test dumps that memory through the QEMU monitor
#define SELFTEST_LOG 0x0E000000u
#define SELFTEST_LOG_SIZE 0x10000u
static uint32_t log_len;
void outbyte(char8 c) { plat_putc(c); if (log_len < SELFTEST_LOG_SIZE) R8(SELFTEST_LOG + log_len++) = (uint8_t)c; }
#else
void outbyte(char8 c) { plat_putc(c); }
#endif

// ---------------------------------------------------------------------------------------------------------------
// Bitstream into the PL through the PCAP, the sequence of Xilinx' FSBL (pcap.c). The file must be a .bit.bin from
// "bootgen -process_bitstream bin", already in DDR. Unchanged from the firmware that was verified on the board.
static int pcap_load(uint32_t src, uint32_t bytes) {
    R32(DCFG_BASE + DCFG_UNLOCK) = 0x757BDF0D;
    R32(DCFG_BASE + DCFG_INT_STS) = 0xFFFFFFFF;

    // PS to PL level shifters on (the SLCR is locked after ps7_init)
    R32(SLCR_UNLOCK) = 0xDF0D;
    R32(SLCR_LVL_SHFTR_EN) = 0x0A;
    R32(SLCR_LOCK) = 0x767B;

    uint32_t ctrl = R32(DCFG_BASE + DCFG_CTRL);
    R32(DCFG_BASE + DCFG_CTRL) = ctrl | 0x04000000;                       // PCAP mode
    ctrl = R32(DCFG_BASE + DCFG_CTRL);

    // PROG_B high, low, wait for INIT to drop, high again, wait for INIT
    R32(DCFG_BASE + DCFG_CTRL) = ctrl | 0x40000000;
    R32(DCFG_BASE + DCFG_CTRL) = ctrl & ~0x40000000;
    for (uint32_t t = 0; R32(DCFG_BASE + DCFG_STATUS) & 0x10; ) if (++t > 10000000) return -1;
    R32(DCFG_BASE + DCFG_CTRL) = ctrl | 0x40000000;
    for (uint32_t t = 0; !(R32(DCFG_BASE + DCFG_STATUS) & 0x10); ) if (++t > 10000000) return -2;

    R32(DCFG_BASE + DCFG_INT_STS) = 0xFFFFFFFF;
    if (R32(DCFG_BASE + DCFG_STATUS) & 0x80000000) return -3;             // DMA queue full

    R32(DCFG_BASE + DCFG_MCTRL) &= ~0x10u;                                // no PCAP loopback
    R32(DCFG_BASE + DCFG_CTRL)  &= ~0x02000000u;                          // not encrypted
    R32(DCFG_BASE + DCFG_DMA_SRC)      = src | 1;
    R32(DCFG_BASE + DCFG_DMA_DEST)     = 0xFFFFFFFF;                      // to the PCAP
    R32(DCFG_BASE + DCFG_DMA_SRC_LEN)  = bytes / 4;
    R32(DCFG_BASE + DCFG_DMA_DEST_LEN) = 0;

    for (uint32_t t = 0; !(R32(DCFG_BASE + DCFG_INT_STS) & 0x2000); ) if (++t > 200000000) return -4;   // DMA done
    for (uint32_t t = 0; !(R32(DCFG_BASE + DCFG_INT_STS) & 0x4); )    if (++t > 200000000) return -5;   // PL done
    if (R32(DCFG_BASE + DCFG_INT_STS) & 0x00F4C800) return -6;                                          // error flags
    return 0;
}

int plat_bitstream_load(uint32_t src, uint32_t bytes) {
    int r = pcap_load(src, bytes);
    if (r) return r;
#ifndef NO_PS7_INIT
    ps7_post_config();
#endif
    return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// I2C0 to the ADV7511: the Xilinx driver does the transfers (polled), the register sequence below is ours.
#define ADV 0x39                                  // 7-bit address of the ADV7511 on the ZedBoard
static XIicPs iic;

static int i2c_idle(void) {
    for (uint32_t t = 0; t < 2000000; t++) if (!XIicPs_BusIsBusy(&iic)) return 0;
    return -1;
}

int plat_i2c_init(void) {
    XIicPs_Config *cfg = XIicPs_LookupConfig(XPAR_XIICPS_0_DEVICE_ID);
    if (!cfg) return -1;
    if (XIicPs_CfgInitialize(&iic, cfg, cfg->BaseAddress) != XST_SUCCESS) return -2;
    if (XIicPs_SetSClk(&iic, 100000) != XST_SUCCESS) return -3;      // the driver rounds this to what the dividers allow (90 kHz)
    return 0;
}

int adv_w(uint8_t reg, uint8_t val) {
    uint8_t b[2] = { reg, val };
    if (i2c_idle()) return -1;
    if (XIicPs_MasterSendPolled(&iic, b, 2, ADV) != XST_SUCCESS) return -1;
    return i2c_idle();
}

int adv_r(uint8_t reg, uint8_t *val) {
    if (i2c_idle()) return -1;
    XIicPs_SetOptions(&iic, XIICPS_REP_START_OPTION);                 // no stop between the register address and the read
    int r = XIicPs_MasterSendPolled(&iic, &reg, 1, ADV);
    XIicPs_ClearOptions(&iic, XIICPS_REP_START_OPTION);
    if (r != XST_SUCCESS) return -1;
    if (XIicPs_MasterRecvPolled(&iic, val, 1, ADV) != XST_SUCCESS) return -1;
    return i2c_idle();
}

// ---------------------------------------------------------------------------------------------------------------
// ADV7511 HDMI transmitter on the ZedBoard. Input: 16-bit YCbCr 4:2:2 with separate syncs from the PL
// (hdl-side video_out_adv7511.v), output RGB through the chip's color space converter. Register values are the ones
// of Linux' adv7511 driver with the settings of ADI's ZedBoard device tree (input id 1, style 1, right justified,
// clock delay 0, 8 bit)

// BT.601 limited range (what video_out_adv7511.v converts with), columns Cr, Y, Cb, in the scale of the Linux driver table (1.0 = 0x400 * 1.004)
static const uint16_t csc_ycbcr_to_rgb[12] = {
    0x0668, 0x04ad, 0x0000, 0x1c81, 0x1cbc, 0x04ad, 0x1e6d, 0x0221, 0x0000, 0x04ad, 0x0819, 0x1ba9 };

int adv_set_csc(const uint16_t c[12]) {
    if (adv_w(0x1A, 0x20 | ((c[1] >> 8) & 0x1F))) return -1;                  // CSC update mode on
    for (int i = 0; i < 12; i++) {
        if (i != 1 && adv_w(0x18 + 2 * i, (c[i] >> 8) & 0x1F)) return -1;
        if (adv_w(0x19 + 2 * i, c[i] & 0xFF)) return -1;
    }
    if (adv_w(0x18, 0xC0 | ((c[0] >> 8) & 0x1F))) return -1;                  // CSC on, scaling 4
    return adv_w(0x1A, (c[1] >> 8) & 0x1F);                                   // update mode off
}

int adv7511_init(void) {
    uint8_t id_hi = 0, id_lo = 0;
    int rd = adv_r(0xF5, &id_hi) | adv_r(0xF6, &id_lo);
    xil_printf("[fw] ADV7511 id %04x%s\r\n", id_hi << 8 | id_lo, rd ? " (read failed)" : "");

    if (adv_w(0x41, 0x10)) return -1;          // power up
    if (adv_w(0xD6, 0xC0)) return -1;          // ignore the hot plug pin
    static const uint8_t fixed[][2] = { {0x98,0x03}, {0x9A,0xE0}, {0x9C,0x30}, {0x9D,0x61}, {0xA2,0xA4}, {0xA3,0xA4},
                                        {0xE0,0xD0}, {0xF9,0x00}, {0x55,0x02} };
    for (unsigned i = 0; i < sizeof fixed / sizeof fixed[0]; i++)
        if (adv_w(fixed[i][0], fixed[i][1])) return -1;

    if (adv_w(0x15, 0x01)) return -1;          // input: 16-bit YCbCr 4:2:2, separate syncs
    if (adv_w(0x16, 0x38)) return -1;          // 8 bit, style 1, output RGB 4:4:4
    if (adv_w(0x48, 0x08)) return -1;          // right justified
    if (adv_w(0xD0, 0x0C)) return -1;          // no sync pulse timing generation
    if (adv_w(0xBA, 0x60)) return -1;          // clock delay for the input clock

    if (adv_set_csc(csc_ycbcr_to_rgb)) return -1;

    if (adv_w(0x17, 0x00)) return -1;          // sync polarity as it comes, 4:3
    if (adv_w(0xAF, 0x06)) return -1;          // HDMI mode
    return 0;
}

// the ADV7511 powers itself down (and forgets part of its setup) when the sink drops the hot plug line: set it up again
void plat_hdmi_check(void) {
#ifdef QEMU_NO_I2C
    return;
#else
    uint8_t pd;
    if (!adv_r(0x41, &pd) && (pd & 0x40)) { adv7511_init(); xil_printf("\r\n[fw] hdmi was powered down, set up again\r\n"); }
#endif
}

// ---------------------------------------------------------------------------------------------------------------
// Video: an indexed 8-bit frame buffer in DDR read by the VDMA, palette and scaling are in the PL (indexed_scaler)
#define VDMA_CR     0x00
#define VDMA_SR     0x04
#define VDMA_VSIZE  0x50
#define VDMA_HSIZE  0x54
#define VDMA_STRIDE 0x58
#define VDMA_ADDR1  0x5C

static void fill32(uint32_t addr, uint32_t bytes, uint32_t v) {
    volatile uint32_t *p = (volatile uint32_t *)addr;
    for (uint32_t i = 0; i < bytes / 4; i++) p[i] = v;
}

static int vdma_start(uint32_t width, uint32_t height) {
    R32(VDMA_BASE + VDMA_CR) = 0x4;                                     // reset
    for (uint32_t t = 0; R32(VDMA_BASE + VDMA_CR) & 0x4; ) if (++t > 1000000) return -1;
    R32(VDMA_BASE + VDMA_CR)     = 0x3;                                 // run, circular (the one frame repeats)
    R32(VDMA_BASE + VDMA_ADDR1)  = FB_BASE;
    R32(VDMA_BASE + VDMA_STRIDE) = width;                               // the frame buffer has no padding between lines
    R32(VDMA_BASE + VDMA_HSIZE)  = width;                               // bytes per line: 8-bit pixels
    R32(VDMA_BASE + VDMA_VSIZE)  = height;                              // last: starts the transfer
    return 0;
}

// ---------------------------------------------------------------------------------------------------------------
// The core: held in reset by GPIO bit 0, enabled by bit 1
static void delay(volatile uint32_t n) { while (n--) ; }

void core_hold(void) { R32(GPIO_CTRL_BASE) = 0x1; }

void core_start(void) {
    R32(GPIO_CTRL_BASE) = 0x1;       // reset, not enabled
    delay(100000);
    R32(GPIO_CTRL_BASE) = 0x0;       // reset released, the instruction cache clears its valid bits
    delay(100000);
    R32(GPIO_CTRL_BASE) = 0x2;       // run
}

uint32_t plat_core_status(void) { return R32(GPIO_CTRL_BASE + 8); }

// Colour matrix chosen by the host for experiments: poke the magic and the 12 coefficients (Cr, Y, Cb columns) to CSC_MBOX before the start command.
#define CSC_MBOX  0x0F000000u
#define CSC_MAGIC 0xC5C0DE01u

void plat_prepare(uint32_t width, uint32_t height) {
#ifndef KEEP_MBOX                    // the QEMU test pre-fills the console ring
    fill32(MBOX_BASE, MBOX_SIZE, 0);
#endif
    fill32(LAUNCH_BASE, LAUNCH_SIZE, 0);
    fill32(FB_BASE, (width * height + 3) & ~3u, 0);
    core_hold();                     // keep the core in reset until everything is set up
    int e = vdma_start(width, height);
    xil_printf("[fw] video %ux%u, vdma %s\r\n", width, height, e ? "failed" : "started");
#ifdef QEMU_NO_I2C                   // QEMU has no I2C controller: every transfer would run into the driver's timeout
    xil_printf("[fw] hdmi skipped (QEMU)\r\n");
#else
    if (plat_i2c_init()) xil_printf("[fw] i2c init failed\r\n");
    e = adv7511_init();
    xil_printf("[fw] hdmi %s\r\n", e ? "i2c errors (no picture?)" : "configured");
#endif
    if (R32(CSC_MBOX) == CSC_MAGIC) {
        uint16_t c[12];
        for (int i = 0; i < 12; i++) c[i] = (uint16_t)R32(CSC_MBOX + 4 + 4 * i);
        xil_printf("[fw] hdmi colour matrix from the host: %s\r\n", adv_set_csc(c) ? "i2c error" : "applied");
    }
}

// ---------------------------------------------------------------------------------------------------------------
// PS push buttons. The level that is idle is whatever the pin reads at init (the polarity is not assumed); a press is a
// change from it that lasts about 40 ms. The release is waited for, so one press gives one event.
static uint32_t btn_idle;

static uint32_t btn_read(void) { return R32(PS_GPIO_DATA1_RO) & PS_BTN_MASK; }

void plat_button_init(void) { btn_idle = btn_read(); }

int plat_button_pressed(void) {
    if (btn_read() == btn_idle) return 0;
    usleep(40000);
    if (btn_read() == btn_idle) return 0;
    while (btn_read() != btn_idle) usleep(10000);
    return 1;
}
