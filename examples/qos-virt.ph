# LP64 register callbacks for QOS uart16550_t. Restrict this console to
# con0 on virt. Unexpected register addresses halt in place.
registers Uart = { data: u8 @0 rw, ier: u8 @1 wo, lcr: u8 @3 wo, lsr: u8 @5 ro }
device con0 : Uart = 0x10000000

section rodata
message : array 16 u8
message = b"Phantasm -> QOS\n"

# Both callbacks select the same console. Their caller-visible labels
# are explicit Ident arguments. The offset is a signed byte displacement.
select_uart : macro Reg Reg Ident
select_uart 'addr 'base 'data =
  pseudo mmio 'base <- &con0
  beq 'addr, 'base, .'data

route_offset : macro Branch Reg Reg Reg Val Ident
route_offset 'branch 'addr 'base 'tmp 'off 'target =
  addi 'tmp <- 'addr, 'off
  'branch 'tmp, 'base, .'target

uart_store : macro Store Ident Reg Reg
uart_store 'op 'field 'base 'value =
  mmio 'op Uart.'field['base] <- 'value

section text
extern console_write : entry (a0 : *u8, a1 : u32) -> (a0 : u32)
export greet : entry () -> (a0 : u32)
greet:
  addi sp <- sp, -16
  sd 8[sp] <- ra
  pseudo lla a0 <- &message
  addiw a1 <- zero, 16
  pseudo call console_write
  ld ra <- 8[sp]
  addi sp <- sp, 16
  pseudo ret

# uint8_t rd(uintptr_t address)
export uart_read : entry (a0 : u64) -> (a0 : u8)
uart_read:
  select_uart a0 t0 data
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
export uart_write : entry (a0 : u64, a1 : u8) -> ()
uart_write:
  select_uart a0 t0 data
  route_offset beq a0 t0 t1 -1 ier
  route_offset bne a0 t0 t1 -3 bad
  uart_store sb lcr t0 a1
  jal zero, .done
.data:
  uart_store sb data t0 a1
  jal zero, .done
.ier:
  uart_store sb ier t0 a1
.done:
  fence iorw, iorw
  pseudo ret
.bad:
  jal zero, .bad
