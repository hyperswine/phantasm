section text
extern triple : entry (a0 : u32) -> (a0 : u32)
extern combine : entry (a0 : u32, a1 : u32) -> (a0 : u32)
extern edge : entry (a0 : u32, a1 : u32, a2 : u32, a3 : u32, a4 : u32, a5 : u32, a6 : u32, a7 : u32) -> (a0 : u32)

export quadruple : entry (a0 : u32) -> (a0 : u32)
quadruple:
  addi sp <- sp, -16
  sw 0[sp] <- ra
  sw 8[sp] <- s0
  addi s0 <- a0, 0
  pseudo call triple
  add a0 <- a0, s0
  lw s0 <- 8[sp]
  lw ra <- 0[sp]
  addi sp <- sp, 16
  pseudo ret

export fpr_fn_peer : entry (a0 : u32, a1 : u32) -> (a0 : u32)
fpr_fn_peer:
  xor a0 <- a0, a1
  addi a1 <- zero, 123
  pseudo ret
