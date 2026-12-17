// Hand written replacement for the xparameters.h that Vitis generates from the exported hardware. The Xilinx drivers
// in vendor/ read their device tables (the *_g.c files) from these names.
// Every value here must agree with the PS settings in bd/system.tcl; the source of each one is noted next to it.
#ifndef XPARAMETERS_H
#define XPARAMETERS_H

#include "xparameters_ps.h"                     // fixed PS addresses (XPS_*), SCU/global timer addresses

// ---- CPU: PCW_ACT_APU_PERIPHERAL_FREQMHZ 666.666687. The global timer (used by usleep) runs at half of it.
// (XPAR_CPU_CORTEXA9_CORE_CLOCK_FREQ_HZ is derived from the _0_ value in xparameters_ps.h)
#define XPAR_CPU_CORTEXA9_0_CPU_CLK_FREQ_HZ     666666687U
#define XPAR_CPU_CORTEXA9_1_CPU_CLK_FREQ_HZ     666666687U

// ---- UART1 (the USB-UART of the board): PCW_ACT_UART_PERIPHERAL_FREQMHZ 50
#define XPAR_XUARTPS_NUM_INSTANCES              1U
#define XPAR_XUARTPS_0_DEVICE_ID                0U
#define XPAR_XUARTPS_0_BASEADDR                 0xE0001000U
#define XPAR_XUARTPS_0_UART_CLK_FREQ_HZ         50000000U
#define XPAR_XUARTPS_0_HAS_MODEM                0U

// ---- xil_printf only prints when a standard output is defined; the bytes go through outbyte() in platform.c to UART1
#define STDOUT_BASEADDRESS                      XPAR_XUARTPS_0_BASEADDR

// ---- I2C0 on EMIO, to the ADV7511: PCW_I2C_PERIPHERAL_FREQMHZ 111.111115 (the CPU 1x clock)
#define XPAR_XIICPS_NUM_INSTANCES               1U
#define XPAR_XIICPS_0_DEVICE_ID                 0U
#define XPAR_XIICPS_0_BASEADDR                  0xE0004000U
#define XPAR_XIICPS_0_I2C_CLK_FREQ_HZ           111111115U

// ---- SD 0 on MIO 40..45 with card detect on MIO 47 and write protect on MIO 46: PCW_ACT_SDIO_PERIPHERAL_FREQMHZ 50
#define XPAR_XSDPS_NUM_INSTANCES                1U
#define XPAR_XSDPS_0_DEVICE_ID                  0U
#define XPAR_XSDPS_0_BASEADDR                   0xE0100000U
#define XPAR_XSDPS_0_SDIO_CLK_FREQ_HZ           50000000U
#define XPAR_XSDPS_0_HAS_CD                     1U
#define XPAR_XSDPS_0_HAS_WP                     1U
#define XPAR_XSDPS_0_BUS_WIDTH                  4U      // XSDPS_WIDTH_4
#define XPAR_XSDPS_0_MIO_BANK                   0U      // only used for the UltraScale+ bank-2 voltage handling
#define XPAR_XSDPS_0_HAS_EMIO                   0U
#define XPAR_XSDPS_0_IS_CACHE_COHERENT          0U

#endif
