# FENCEs between dependent ops, around branches and between a divide and its consumer.
# They are decoded and committed as no-ops: values, PCs and ordering must be unchanged.
.section .text.init
.globl _start
_start:
  li   x1, 7
  li   x2, 3
  fence
  add  x3, x1, x2
  fence rw, rw
  mul  x4, x3, x1
  fence iorw, iorw
  div  x5, x4, x2
  fence
  fence
  add  x6, x5, x5
  beq  x6, x0, 1f
  fence rw, rw
  addi x7, x6, 1
1:
  fence
  bne  x7, x0, 2f
  addi x8, x0, 1
2:
  jal  x9, 3f
  fence
  addi x10, x0, 2
3:
  fence iorw, iorw
  auipc x9, 0
  jalr x11, 12(x9)             # skips the addi below, lands on the final fence
  addi x12, x0, 3
  fence
  .word 0x00000000   # halt marker
