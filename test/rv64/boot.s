# QEMU virt, no firmware. A nonzero exit from the test device means failure.
.option norvc
.option norelax
.section .text.boot,"ax"
.globl _start
_start:
    li sp, 0x80010000
    li s0, 431
    li s1, 729
    call myroutine
    li t0, 0x80010000
    bne sp, t0, fail
    li t0, 431
    bne s0, t0, fail
    li t0, 729
    bne s1, t0, fail
    li t0, 0x100000
    li t1, 0x5555
    sw t1, 0(t0)
passed:
    j passed
fail:
    li t0, 0x100000
    li t1, 0x13333
    sw t1, 0(t0)
    j fail

.globl print_byte
print_byte:
    andi t0, sp, 15
    bnez t0, fail
    li t0, 0x10000000
    sb a0, 0(t0)
    .irp r,a0,a1,a2,a3,a4,a5,a6,a7,t0,t1,t2,t3,t4,t5,t6
      li \r, -1
    .endr
    ret
