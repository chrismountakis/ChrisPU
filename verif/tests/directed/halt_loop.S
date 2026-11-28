# Loop, then the all-zero halt marker. The halt flag must rise only after the whole loop has
# committed (1 + 5*3 + 1 = 17 instructions) and nothing may commit after it. The harness reports
# late_commits and the comparison checks the retire count against Spike.
.section .text.init
.globl _start
_start:
  addi x2, x0, 5
loop:
  addi x1, x1, 1
  addi x2, x2, -1
  bne  x2, x0, loop
  addi x3, x0, 7
  .word 0x00000000   # halt marker
