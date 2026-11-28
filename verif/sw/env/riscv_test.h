// riscv-tests environment for GoonChrisPU (bare metal, no CSRs, no memory-mapped tohost).
// pass: the all-zero word is the CPU's end-of-program marker (done_flag)
// fail: x31 = -1, then halt; gp (TESTNUM) holds the failing test number
#ifndef _ENV_GOONCHRISPU_H
#define _ENV_GOONCHRISPU_H

#define RVTEST_RV32U  .macro init; .endm
#define RVTEST_RV64U  RVTEST_RV32U
#define RVTEST_RV32UF RVTEST_RV32U
#define TESTNUM gp

#define RVTEST_CODE_BEGIN  .section .text.init; .align 6; .globl _start; _start:
#define RVTEST_CODE_END

#define RVTEST_PASS  .word 0x00000000;
#define RVTEST_FAIL  addi x31, x0, -1; .word 0x00000000;

#define RVTEST_DATA_BEGIN  .align 4;
#define RVTEST_DATA_END

#endif
