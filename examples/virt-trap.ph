# Direct mtvec on QEMU virt, hart 0. The interrupted stack must have
# 16 free bytes. Only machine ECALL and machine software IRQ are expected.
extension zicsr
registers Clint = { msip: u32 @0 rw }
device local_irq : Clint = 0x02000000
struct Counts = { last: u8, calls: u32, irqs: u16 }

section bss
events : Counts
events = reserve

section text
trap vector : none -> none
vector =
  addi sp <- sp, -16
  sd 0[sp] <- t0
  sd 8[sp] <- t1
  csrr t0 <- mcause
  blt t0, zero, .interrupt
  addi t1 <- zero, 11
  bne t0, t1, .unexpected
  csrr t0 <- mepc
  addi t0 <- t0, 4
  csrw mepc <- t0
  pseudo lla t0 <- &events
  lw t1 <- Counts.calls[t0]
  addi t1 <- t1, 1
  sw Counts.calls[t0] <- t1
  jal zero, .done
.interrupt:
  slli t0 <- t0, 1
  addi t1 <- zero, 6
  bne t0, t1, .unexpected
  pseudo mmio t0 <- &local_irq
  mmio sw Clint.msip[t0] <- zero
  fence iorw, iorw
  pseudo lla t0 <- &events
  lhu t1 <- Counts.irqs[t0]
  addi t1 <- t1, 1
  sh Counts.irqs[t0] <- t1
.done:
  csrr t1 <- mcause
  sb Counts.last[t0] <- t1
  ld t1 <- 8[sp]
  ld t0 <- 0[sp]
  addi sp <- sp, 16
  mret
.unexpected:
  jal zero, .unexpected

# A single-hart snapshot of the counters while local interrupts are masked.
export snapshot : none -> u32
snapshot =
  pseudo irq_save t2
  pseudo lla t0 <- &events
  lw a0 <- Counts.calls[t0]
  lhu t1 <- Counts.irqs[t0]
  slliw a0 <- a0, 8
  addw a0 <- a0, t1
  lbu t1 <- Counts.last[t0]
  slliw a0 <- a0, 8
  addw a0 <- a0, t1
  pseudo irq_restore t2
  pseudo ret
