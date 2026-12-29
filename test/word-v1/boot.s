# Both widths use the same RV virt boot code. Success requires the UART
# marker as well as a clean finisher exit. A trap cannot masquerade as OK.
.option norvc
.option norelax
.section .text.boot,"ax"
.globl _start
_start:
    li sp, 0x80010000
    li s0, 431
    li s1, 729
    li s11, 51
    li tp, 123
    li gp, 234
    li a0, -1
    call quadruple
    li t0, -4
    bne a0, t0, fail
    call saved
    # The high bit must survive both nested crossings.
    li a0, 17
    li a1, 1
    slli a1, a1, TOP
    addi a1, a1, 7
    call combine
    li t0, 1
    slli t0, t0, TOP
    addi t0, t0, 39
    bne a0, t0, fail
    call saved
    li a0, 3
    li a1, 11
    li a2, 12
    li a3, 13
    li a4, 14
    li a5, 15
    li a6, 16
    li a7, 5
    call edge
    li t0, -2
    bne a0, t0, fail
    call saved
    li t0, 0x10000000
    li t1, 75
    sb t1, 0(t0)
    li t0, 0x100000
    li t1, 0x5555
    sw t1, 0(t0)
passed:
    j passed
saved:
    li t0, 0x80010000
    bne sp, t0, fail
    li t0, 431
    bne s0, t0, fail
    li t0, 729
    bne s1, t0, fail
    li t0, 51
    bne s11, t0, fail
    li t0, 123
    bne tp, t0, fail
    li t0, 234
    bne gp, t0, fail
    ret
fail:
    li t0, 0x100000
    li t1, 0x13333
    sw t1, 0(t0)
    j fail
