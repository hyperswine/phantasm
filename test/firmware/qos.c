/* Minimal QOS virt console firmware. The driver and ops table come from
 * the QOS checkout. Register accesses cross back into Phantasm. */
#include "hal/drivers/uart16550.h"

extern uint8_t uart_read(uintptr_t);
extern void uart_write(uintptr_t, uint8_t);
extern uint32_t greet(void);

static uart16550_t console = { .base = CON0, .rd = uart_read, .wr = uart_write };

uint32_t console_write(const uint8_t *bytes, uint32_t length) {
    uint32_t i = 0;
    while (i < length)
        i += uart16550_ops.write(&console, bytes + i, length - i);
    return i;
}

int firmware(void) {
    if (uart16550_ops.version != QOS_CONSOLE_OPS_VERSION) return 1;
    uart16550_ops.open(&console);
    uart16550_ops.arm(&console, 0, 0);
    return greet() != 16;
}
