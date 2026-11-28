# Return address stack stress. Deep recursion (more levels than the stack has entries), a return
# that goes somewhere other than its call site, a return with an offset, indirect calls, and calls
# and returns on the wrong path of a branch that an LCG makes unpredictable. Spike checks the result.
.section .text.init
.globl _start
_start:
  la   sp, stack_top
  lui  x10, 0x41C65
  addi x10, x10, -403          # LCG multiplier
  addi x11, x0, 1234
  addi x6,  x0, 7              # seed
  addi x25, x0, 0              # checksum
  addi x24, x0, 50             # iterations
loop:
  mul  x6, x6, x10
  add  x6, x6, x11
  srli x3, x6, 13
  andi x3, x3, 1
  beq  x3, x0, skip            # hard to predict: calls on both paths
  jal  ra, leaf_a
  jal  ra, leaf_b
  j    after
skip:
  jal  ra, leaf_b
  jal  ra, leaf_b
after:
  addi a0, x0, 13              # deeper than the 8-entry stack
  jal  ra, rec
  add  x25, x25, a0
  jal  ra, wanderer            # returns to an address other than the call site
  addi x25, x25, 1             # skipped when wanderer returns elsewhere
wander_done:
  la   t0, leaf_a              # indirect call
  jalr ra, 0(t0)
  la   t0, off_ret
  jalr ra, 0(t0)               # callee returns with an offset
  addi x25, x25, 3
  andi x7, x6, 3
  beq  x7, x0, nested
  addi x24, x24, -1
  bne  x24, x0, loop
  j    done
nested:
  jal  ra, outer
  addi x24, x24, -1
  bne  x24, x0, loop
done:
  j    finish

leaf_a:
  addi x25, x25, 5
  ret
leaf_b:
  addi x25, x25, 7
  ret

# a0 = n: returns n + (n-1) + ... + 1 in a0, recursion depth n
rec:
  beq  a0, x0, rec_base
  addi sp, sp, -8
  sw   ra, 0(sp)
  sw   a0, 4(sp)
  addi a0, a0, -1
  jal  ra, rec
  lw   t1, 4(sp)
  add  a0, a0, t1
  lw   ra, 0(sp)
  addi sp, sp, 8
  ret
rec_base:
  ret

wanderer:
  la   ra, wander_done         # overwrite ra: the stack still holds the call site
  ret

off_ret:
  addi ra, ra, -4
  jalr x0, 8(ra)               # to ra + 4: skips nothing important, offset is not 0

outer:
  addi sp, sp, -4
  sw   ra, 0(sp)
  jal  ra, mid
  lw   ra, 0(sp)
  addi sp, sp, 4
  ret
mid:
  addi sp, sp, -4
  sw   ra, 0(sp)
  jal  ra, leaf_a
  jal  ra, leaf_b
  lw   ra, 0(sp)
  addi sp, sp, 4
  ret

finish:
  .word 0x00000000   # halt marker, after all the code so nothing is fetched past it

.section .data
.align 4
stack_base:
  .space 512
stack_top:
