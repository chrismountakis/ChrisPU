# Startup for the board: the core resets to CORE_BASE, where this code is linked
    .section .text.init
    .globl _start
_start:
    la   sp, _stack_top
    la   t0, __bss_start
    la   t1, __bss_end
1:  bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b
2:  li   a0, 0
    li   a1, 0
    call main
    .word 0x00000000        # halt marker: main returned (only the timedemo build does)

    .section .rodata
    .align 4
    .globl wad_start, wad_end
wad_start:
    .incbin WAD_PATH
wad_end:
