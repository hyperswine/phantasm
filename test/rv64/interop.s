# Exercises both call directions and the word representation above bit 62.
.option norvc
.option norelax
.section .text.boot,"ax"
.globl _start
_start:
    li sp, 0x80010000
    li s0, 431
    li s1, 729
    li a0, 0x1000000000000007
    call quadruple
    li t0, 0x400000000000001c
    bne t0, a0, fail
    call check_saved
    li a0, 0x1000000000000007
    li a1, 8
    call product_plus
    li t0, 0x900000000000003f
    bne t0, a0, fail
    call check_saved
    li a0, 17
    li a1, -1
    call product_plus
    bnez a0, fail
    call check_saved
    li t0, 0x100000
    li t1, 0x5555
    sw t1, 0(t0)
passed:
    j passed
check_saved:
    li t0, 0x80010000
    bne sp, t0, fail
    li t0, 431
    bne s0, t0, fail
    li t0, 729
    bne s1, t0, fail
    ret
fail:
    li t0, 0x100000
    li t1, 0x13333
    sw t1, 0(t0)
    j fail
