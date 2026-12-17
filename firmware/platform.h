// Board specific code: everything that depends on our own hardware design (the PL blocks in hardware/bd/system.tcl, the ADV7511 on
// the board, the memory map in software/common/boardmap.h). The generic drivers (UART, I2C, SD, FAT) are the Xilinx ones in vendor/.
#ifndef PLATFORM_H
#define PLATFORM_H
#include <stdint.h>

// ---- UART (Xilinx uartps driver). xil_printf prints through plat_putc via outbyte()
void plat_uart_init(void);
void plat_putc(int c);
int  plat_getc(void);                  // waits for a byte
int  plat_rx_ready(void);              // a byte is waiting
int  plat_rx_byte(void);               // takes the waiting byte

// ---- bitstream: PCAP load of a .bit.bin that is already in DDR
int  plat_bitstream_load(uint32_t src, uint32_t bytes);

// ---- ADV7511 HDMI transmitter on I2C0 (Xilinx iicps driver)
int  plat_i2c_init(void);
int  adv_w(uint8_t reg, uint8_t val);
int  adv_r(uint8_t reg, uint8_t *val);
int  adv7511_init(void);
int  adv_set_csc(const uint16_t c[12]);

// ---- core and video
void core_hold(void);                  // core in reset
void core_start(void);                 // release the reset and enable
void plat_prepare(uint32_t width, uint32_t height);   // clear the mailboxes and the frame buffer, hold the core, set up VDMA (frame of width x height 8-bit pixels) and HDMI
uint32_t plat_core_status(void);       // low 4 bits {dc_error, ic_error, illegal, done}, the rest is the LSU debug word
void plat_hdmi_check(void);            // sets the HDMI chip up again if it powered itself down

// ---- PS push buttons (the ZedBoard's PS-PB1 and PS-PB2), used as "back to menu"
void plat_button_init(void);
int  plat_button_pressed(void);        // 1 once per press (debounced, the idle level is taken at plat_button_init)

#endif
