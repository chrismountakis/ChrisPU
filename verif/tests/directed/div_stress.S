# Port of the old cocotb div_stress program, made finite. An LCG picks a branch direction that
# gshare cannot learn, so a wrong-path DIV is often killed mid-divide. Each iteration also does
# divide by zero, INT_MIN / -1, and two interleaved MUL chains that keep the shared writeback
# port busy while a DIVU finishes. x25 counts the iterations.
.section .text.init
.globl _start
_start:
  lui  x10, 0x41C65
  addi x10, x10, -403          # x10 = 1103515245 (LCG multiplier)
  addi x11, x0, 1234           # LCG increment
  addi x6,  x0, 1              # seed
  addi x7,  x0, -7
  lui  x13, 0x80000            # x13 = -2^31
  addi x14, x0, -1
  addi x25, x0, 60             # iterations
loop:
  mul  x6, x6, x10
  add  x6, x6, x16             # x16 = last divide of the previous iteration
  add  x6, x6, x11
  mul  x17, x6, x6
  mul  x17, x17, x6
  srli x3, x17, 16
  andi x3, x3, 1
  beq  x3, x0, skip
  div  x4, x13, x7             # killed when the beq was mispredicted
  rem  x5, x6, x7
skip:
  divu x8, x6, x7
  .rept 14
  mul  x20, x20, x10
  mul  x21, x21, x11
  .endr
  remu x9, x6, x0              # by zero
  div  x12, x13, x14           # overflow
  rem  x15, x13, x14           # overflow
  div  x16, x6, x0             # by zero
  addi x25, x25, -1
  bne  x25, x0, loop
  .word 0x00000000   # halt marker
