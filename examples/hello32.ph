section rodata

mystr : array 14 u8
mystr = b"hello, world!\0"

section text

extern print_byte : u8 -> none

export myroutine : none -> none
myroutine =
  addi sp <- sp, -16
  sw 4[sp] <- ra
  sw 0[sp] <- s0
  pseudo lla s0 <- &mystr

  .loop:
    lbu a0 <- 0[s0]
    beq a0, zero, .done
    pseudo call print_byte
    addi s0 <- s0, 1
    jal zero, .loop

  .done:
    lw s0 <- 0[sp]
    lw ra <- 4[sp]
    addi sp <- sp, 16
    pseudo ret
