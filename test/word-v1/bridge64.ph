section text
extern triple : entry (a0 : u64) -> (a0 : u64)
extern combine : entry (a0 : u64, a1 : u64) -> (a0 : u64)
extern edge : entry (a0 : u64, a1 : u64, a2 : u64, a3 : u64, a4 : u64, a5 : u64, a6 : u64, a7 : u64) -> (a0 : u64)

export quadruple : entry (a0 : u64) -> (a0 : u64)
quadruple:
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

export fpr_fn_peer : entry (a0 : u64, a1 : u64) -> (a0 : u64)
fpr_fn_peer:
  xor a0 <- a0, a1
  addi a1 <- zero, 123
  pseudo ret
