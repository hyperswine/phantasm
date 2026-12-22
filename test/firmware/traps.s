.option norvc
.option norelax
.section .text.boot,"ax"
.globl _start
_start:
  li sp, 0x80010000
  la t0, vector
  csrw mtvec, t0
  csrci mstatus, 8
  call snapshot
  bnez a0, fail
  csrr t2, mstatus
  andi t2, t2, 8
  bnez t2, fail
  li t0, 177
  li t1, 255
  ecall
  li a1, 177
  bne t0, a1, fail
  li a1, 255
  bne t1, a1, fail
  call snapshot
  li a1, 0x1000b
  bne a0, a1, fail

  # Queue a real machine software interrupt while MIE is clear.
  li a1, 0x2000000
  li a2, 1
  sw a2, 0(a1)
  fence iorw, iorw
  csrsi mie, 8
  li t0, 555
  li t1, 432
  csrsi mstatus, 8
wait:
  lw a2, 0(a1)
  bnez a2, wait
  li a1, 555
  bne t0, a1, fail
  li a1, 432
  bne t1, a1, fail
  call snapshot
  li a1, 0x10103
  bne a0, a1, fail
  csrr t2, mstatus
  andi t2, t2, 8
  beqz t2, fail
  li a1, 0x80010000
  bne sp, a1, fail
  li a1, 0x10000000
  li a2, 33
  sb a2, 0(a1)
  li a1, 0x5555
  j exit
fail:
  li a1, 0x13333
exit:
  li a2, 0x100000
  sw a1, 0(a2)
  j exit
