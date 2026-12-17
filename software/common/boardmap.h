// Physical memory map of the ZedBoard build, shared by the core software, the ARM firmware and the testbench.
// The core sees the DDR at its physical address (0..512 MB) and the I/O above it, see hardware/bd/system.tcl.
#ifndef BOARDMAP_H
#define BOARDMAP_H

// DDR, 512 MB. The ARM keeps the first 256 MB, the core owns the rest
#define CORE_BASE      0x10000000u     // reset vector of the core: the program starts here
#define CORE_SIZE      0x08000000u     // 128 MB: program, WAD, heap, stack
#define MBOX_BASE      0x18000000u     // console ring buffer, core writes and the ARM prints
#define MBOX_SIZE      0x00001000u
#define LAUNCH_BASE    0x18001000u     // launch block (menu <-> ARM firmware), see launch_t below
#define LAUNCH_SIZE    0x00001000u
#define FB_BASE        0x18100000u     // frame buffer read by the VDMA

// Video. The game writes an indexed 8-bit frame of FB_WIDTH x FB_HEIGHT (the size the game draws), the VDMA streams it
// to indexed_scaler, which applies the palette, scales it by an integer and centers it in the 720x480 display frame.
// FB_WIDTH, FB_HEIGHT and the scale are what the scaler registers hold at reset: 320x200, 2x (Doom)
#define FB_WIDTH       320
#define FB_HEIGHT      200
#define FB_STRIDE      FB_WIDTH
#define FB_BYTES       (FB_STRIDE * FB_HEIGHT)
#define DISP_WIDTH     640
#define DISP_HEIGHT    480

// Core I/O (AXI), word registers
#define GPIO_IN_BASE   0x40000000u     // +0 buttons [0]=C [1]=D [2]=L [3]=R [4]=U, +8 switches SW0..SW7
#define GPIO_LED_BASE  0x40010000u     // +0 LEDs LD0..LD7
#define SCALER_BASE    0x40030000u     // indexed_scaler, see hardware/rtl/video/indexed_scaler.v
#define SCALER_PAL     0x000           //   palette entry i at +4*i: 0x00RRGGBB
#define SCALER_CTRL    0x400           //   bit 0 enable
#define SCALER_SRC_W   0x404           //   source width in pixels (at most 1024)
#define SCALER_SRC_H   0x408           //   source height in lines
#define SCALER_SCALE   0x40C           //   integer 1..4
#define SCALER_STATUS  0x410           //   [0] showing a picture, [1] input in sync, [31:16] frames shown

// ARM side (PS) addresses
#define GPIO_CTRL_BASE 0x41200000u     // axi_gpio_0: ch1 out {en, rst}, ch2 in status
#define VDMA_BASE      0x43000000u

#define CPU_HZ         100000000u

// Console ring in the mailbox: the core is the producer, the ARM the consumer
typedef struct {
    volatile unsigned head;            // next byte the core writes (counts up forever)
    volatile unsigned tail;            // next byte the ARM reads
    volatile unsigned char buf[MBOX_SIZE - 8];
} mbox_t;

// Launch block: how the menu program on the core and the ARM firmware talk. The console ring above is the other
// channel. Every field has exactly one writer, so no locking is needed.
//   ARM -> core: magic, count, name[], ack_seq, status, err (the firmware rewrites the whole block every time it starts the core)
//   core -> ARM: req_seq, req_entry
// To launch entry n the core writes req_entry = n and then increments req_seq. The firmware sees req_seq != ack_seq,
// copies req_seq into ack_seq, puts the core in reset, loads the entry from the SD card and starts the core again.
// req_entry = LAUNCH_MENU asks for the menu itself (a program that wants to give control back).
#define LAUNCH_MAGIC       0x4C41554Eu     // 'LAUN'
#define LAUNCH_MAX_ENTRIES 16
#define LAUNCH_NAME_LEN    32
#define LAUNCH_MENU        0xFFFFFFFFu
enum { LAUNCH_ST_IDLE = 0, LAUNCH_ST_ERROR = 1 };    // status: ERROR = the last launch failed, err says why (LERR_* in firmware/loader.h)

typedef struct {
    volatile unsigned magic;           // ARM: LAUNCH_MAGIC once the rest of the block is valid
    volatile unsigned count;           // ARM: number of entries in name[]
    volatile unsigned req_seq;         // core: incremented after req_entry is written
    volatile unsigned req_entry;       // core: entry to launch, or LAUNCH_MENU
    volatile unsigned ack_seq;         // ARM: set to req_seq when the request has been taken
    volatile unsigned status;          // ARM: LAUNCH_ST_*
    volatile unsigned err;             // ARM: error code when status is LAUNCH_ST_ERROR
    volatile unsigned entry_launched;  // ARM: index of the entry that was started last, or LAUNCH_MENU
    char name[LAUNCH_MAX_ENTRIES][LAUNCH_NAME_LEN];
} launch_t;

#endif
