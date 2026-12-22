.section .text.boot,"ax"
.globl _start
_start:
  li sp, 0x80010000
  call firmware
  li t1, 0x13333
  bnez a0, exit
  li t1, 0x5555
exit:
  li t0, 0x100000
  sw t1, 0(t0)
  j exit
