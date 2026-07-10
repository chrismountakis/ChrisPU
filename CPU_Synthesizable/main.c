#include <stdio.h>
#include "xparameters.h"
#include "xgpio.h"
#include "xil_io.h"
#include "xil_printf.h"

#define BRAM_INST_ADDR      XPAR_AXI_BRAM_CTRL_0_S_AXI_BASEADDR
#define BRAM_TRACE_ADDR     XPAR_AXI_BRAM_CTRL_1_S_AXI_BASEADDR
#define GPIO_DEVICE_ID      XPAR_AXI_GPIO_0_DEVICE_ID

#define CMD_RESET 0x01 // rst=1, en=0
#define CMD_START 0x02 // rst=0, en=1

int main()
{
    XGpio cpu_gpio;
    int Status;

    xil_printf("\r\n===========================================\r\n");
    xil_printf("  ChrisPU Trace Analyzer — Complex OoO Test \r\n");
    xil_printf("===========================================\r\n");

    Status = XGpio_Initialize(&cpu_gpio, GPIO_DEVICE_ID);
    if (Status != XST_SUCCESS) return XST_FAILURE;

    XGpio_SetDataDirection(&cpu_gpio, 1, 0x0);
    XGpio_SetDataDirection(&cpu_gpio, 2, 0x1);

    XGpio_DiscreteWrite(&cpu_gpio, 1, CMD_RESET);

    uint32_t program[] = {
        0x00500093,  //  0x00  addi x1,  x0, 5         x1  = 5
        0x00300113,  //  0x04  addi x2,  x0, 3         x2  = 3
        0x00A00193,  //  0x08  addi x3,  x0, 10        x3  = 10
        0x00208463,  //  0x0C  beq  x1, x2, +8         NOT TAKEN (5 != 3)

        0x02208233,  //  0x10  mul  x4,  x1, x2        x4  = 15
        0x00500293,  //  0x14  addi x5,  x0, 5         x5  = 5  Independent
        0x00800313,  //  0x18  addi x6,  x0, 8         x6  = 8  Independent

        0x006283B3,  //  0x1C  add  x7,  x5, x6        x7  = 13
        0x02310433,  //  0x20  mul  x8,  x2, x3        x8  = 30
        0x00C00493,  //  0x24  addi x9,  x0, 12        x9  = 12 Independent
        0x00D00513,  //  0x28  addi x10, x0, 13        x10 = 13 Independent
        0x00A485B3,  //  0x2C  add  x11, x9, x10       x11 = 25
        0x40118633,  //  0x30  sub  x12, x3, x1        x12 = 5
        0x002086B3,  //  0x34  add  x13, x1, x2        x13 = 8

        0x00109463,  //  0x38  bne  x1, x1, +8         NOT TAKEN
        0x0011C463,  //  0x3C  blt  x3, x1, +8         NOT TAKEN
        0x00108663,  //  0x40  beq  x1, x1, +12        TAKEN (jumps to 0x4C)

        0x06300713,  //  0x44  addi x14, x0, 99        NO COMMIT
        0x06300793,  //  0x48  addi x15, x0, 99        NO COMMIT

        0x00100713,  //  0x4C  addi x14, x0, 1         x14 = 1
        0x00E707B3,  //  0x50  add  x15, x14, x14      x15 = 2
        0x00F78833,  //  0x54  add  x16, x15, x15      x16 = 4
        0x010808B3,  //  0x58  add  x17, x16, x16      x17 = 8
        0x01188933,  //  0x5C  add  x18, x17, x17      x18 = 16
        0x012909B3,  //  0x60  add  x19, x18, x18      x19 = 32

        0x00100A13,  //  0x64  addi x20, x0, 1         x20 = 1
        0x00200A93,  //  0x68  addi x21, x0, 2         x21 = 2
		0x035A0B33,  //  0x6C  mul  x22, x20, x21      x22 = 2
		0x00218B93,  //  0x70  addi x23, x3, 2         x23 = 12
        0x00308C13,  //  0x74  addi x24, x1, 3         x24 = 8

        0x0000000
    };

    int num_words = sizeof(program) / sizeof(program[0]);
    int num_committed = 28;

    xil_printf("-> Loading %d words to instruction BRAM...\r\n", num_words);

    for (int i = 0; i < num_words; i++) {
        Xil_Out32(BRAM_INST_ADDR + (i * 4), program[i]);
    }

    xil_printf("-> Starting ChrisPU Execution...\r\n");
    XGpio_DiscreteWrite(&cpu_gpio, 1, CMD_START);

    xil_printf("-> Waiting for completion...\r\n");
    while (XGpio_DiscreteRead(&cpu_gpio, 2) == 0) { }

    // 5. Read the Trace Buffer & Print Table
    xil_printf("\r\n======================================================================\r\n");
    xil_printf("  #  | Dest | Result | Exec Cyc | Commit Cyc | Notes\r\n");
    xil_printf("----------------------------------------------------------------------\r\n");

    uint8_t prev_exec = 0;
    for (int i = 0; i < num_committed; i++) {
        uint32_t raw = Xil_In32(BRAM_TRACE_ADDR + (i * 4));

        uint16_t result       = raw & 0x7FF;
        uint8_t  exec_cycle   = (raw >> 11) & 0xFF;
        uint8_t  commit_cycle = (raw >> 19) & 0xFF;
        uint8_t  ldst         = (raw >> 27) & 0x1F;

        const char *note = "";
        if (ldst == 0) {
            note = "branch";
        } else if (i > 0 && exec_cycle < prev_exec) {
            note = "<- OoO!";
        }
        prev_exec = exec_cycle;

        xil_printf("  %2d |  x%-2u |  %4u  |   %3u    |    %3u     | %s\r\n",
                   i, ldst, result, exec_cycle, commit_cycle, note);
    }

    xil_printf("======================================================================\r\n\n");

    return 0;
}