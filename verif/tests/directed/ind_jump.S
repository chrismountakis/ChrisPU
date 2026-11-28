# Indirect jumps and returns, next to branches in the same fetch packet. A function pointer table with a target that
# changes at random (so the BTB's last target is often wrong), calls through it with a zero and a non-zero offset,
# a jump table dispatched with a plain jr, a call in each slot of a packet, a branch right after the call (the return
# lands on it), and an indirect call on the wrong path of a branch that an LCG makes unpredictable.
# Spike checks the result.
.section .text.init
.globl _start
_start:
  la   sp, stack_top
  lui  x10, 0x41C65
  addi x10, x10, -403          # LCG multiplier
  addi x11, x0, 1234
  addi x6,  x0, 9              # seed
  addi x25, x0, 0              # checksum
  addi x24, x0, 300            # iterations
  la   x20, ftab
  la   x21, jtab
loop:
  mul  x6, x6, x10
  add  x6, x6, x11
  srli x3, x6, 14
  andi x3, x3, 3
  slli x3, x3, 2
  add  x3, x20, x3
  lw   t0, 0(x3)               # function pointer, changes at random
  .balign 8
  jalr ra, 0(t0)               # slot 0: indirect call, offset 0
  blez a0, neg                 # slot 1: the instruction the call returns to
  addi x25, x25, 1
neg:
  add  x25, x25, a0
  lw   t1, 0(x3)
  jalr ra, 4(t1)               # offset 4: enters the callee after its first instruction
  add  x25, x25, a0
  .balign 8
  nop
  la   t3, f0
  jalr ra, 0(t3)               # slot 1: a call that always goes to the same place
  add  x25, x25, a0
  srli x4, x6, 9
  andi x4, x4, 3
  slli x4, x4, 2
  add  x4, x21, x4
  lw   t2, 0(x4)
  jr   t2                      # jump table, no link register
case0:
  addi x25, x25, 1
  j    join
case1:
  addi x25, x25, 2
  j    join
case2:
  addi x25, x25, 4
  j    join
case3:
  addi x25, x25, 8
join:
  srli x7, x6, 5
  andi x7, x7, 1
  beq  x7, x0, skip            # hard to predict: an indirect call on one path only
  lw   t4, 4(x20)
  jalr ra, 0(t4)
skip:
  addi x24, x24, -1
  bne  x24, x0, loop
  j    finish

f0:
  addi x25, x25, 3
  addi a0, x0, 5
  ret
f1:
  addi x25, x25, 5
  addi a0, x0, -2
  ret
f2:
  addi x25, x25, 7
  addi a0, x0, 1
  ret
f3:
  addi x25, x25, 11
  addi a0, x0, 0
  ret

finish:
  .word 0x00000000   # halt marker, after all the code so nothing is fetched past it

.section .data
.align 4
ftab:
  .word f0, f1, f2, f3
jtab:
  .word case0, case1, case2, case3
stack_base:
  .space 64
stack_top:
