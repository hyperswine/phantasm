# LP64 register callbacks for QOS uart16550_t. Restrict this console to
# con0 on virt. Unexpected register addresses halt in place.
registers Uart = { data: u8 @0 rw, ier: u8 @1 wo, lcr: u8 @3 wo, lsr: u8 @5 ro }
device con0 : Uart = 0x10000000

section rodata
message : array 16 u8
message = b"Phantasm -> QOS\n"

section text
extern console_write : *u8, u32 -> u32
export greet : none -> u32
greet =
  addi sp <- sp, -16
  sd 8[sp] <- ra
  pseudo lla a0 <- &message
  addiw a1 <- zero, 16
  pseudo call console_write
  ld ra <- 8[sp]
  addi sp <- sp, 16
  pseudo ret

# uint8_t rd(uintptr_t address)
export uart_read : u64 -> u8
uart_read =
  pseudo mmio t0 <- &con0
  beq a0, t0, .data
  addi t1 <- a0, -5
  bne t1, t0, .bad
  mmio lbu a0 <- Uart.lsr[t0]
  pseudo ret
.data:
  mmio lbu a0 <- Uart.data[t0]
  pseudo ret
.bad:
  jal zero, .bad

# void wr(uintptr_t address, uint8_t value)
export uart_write : u64, u8 -> none
uart_write =
  pseudo mmio t0 <- &con0
  beq a0, t0, .data
  addi t1 <- a0, -1
  beq t1, t0, .ier
  addi t1 <- a0, -3
  bne t1, t0, .bad
  mmio sb Uart.lcr[t0] <- a1
  jal zero, .done
.data:
  mmio sb Uart.data[t0] <- a1
  jal zero, .done
.ier:
  mmio sb Uart.ier[t0] <- a1
.done:
  fence iorw, iorw
  pseudo ret
.bad:
  jal zero, .bad
