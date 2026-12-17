@ Cortex-A9 start: the BootROM jumps here with the MMU and caches off
    .section .vectors, "ax"
    .arm
    .globl _start
_start:
    b    reset
    b    .          @ undefined instruction
    b    .          @ supervisor call
    b    .          @ prefetch abort
    b    .          @ data abort
    nop
    b    .          @ irq
    b    .          @ fiq

reset:
    cpsid if, #0x13                 @ supervisor mode, interrupts off
    ldr  sp, =_stack_top
    mov  r0, #0
    mcr  p15, 0, r0, c7, c5, 0      @ invalidate the instruction cache
    mrc  p15, 0, r0, c1, c0, 0
    orr  r0, r0, #(1 << 12)         @ instruction cache on (data side stays uncached, the MMU is off)
    mcr  p15, 0, r0, c1, c0, 0
    ldr  r0, =__bss_start
    ldr  r1, =__bss_end
    mov  r2, #0
1:  cmp  r0, r1
    strlo r2, [r0], #4
    blo  1b
    bl   main
2:  b    2b
