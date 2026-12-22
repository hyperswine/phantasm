section text
extern triple : u64@a0 -> u64@a0

# Call the raw FP-RISC export. Return 3x + x, keeping x in s0.
export quadruple : u64@a0 -> u64@a0
quadruple =
  addi sp <- sp, -16
  sd 0[sp] <- ra
  sd 8[sp] <- s0
  addi s0 <- a0, 0
  pseudo call triple
  add a0 <- a0, s0
  ld s0 <- 8[sp]
  ld ra <- 0[sp]
  addi sp <- sp, 16
  pseudo ret

# The reverse crossing. Implement the raw I64mul adapter in RV64I.
export fpr_fn__x24arc_x2eI64mul : u64@a0, u64@a1 -> u64@a0
fpr_fn__x24arc_x2eI64mul =
  add t0 <- zero, zero
  .loop:
    beq a1, zero, .done
    andi t1 <- a1, 1
    beq t1, zero, .shift
    add t0 <- t0, a0
  .shift:
    slli a0 <- a0, 1
    srli a1 <- a1, 1
    jal zero, .loop
  .done:
    addi a0 <- t0, 0
    pseudo ret
