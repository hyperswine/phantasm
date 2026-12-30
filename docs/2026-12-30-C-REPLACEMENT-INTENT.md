# Phantasm intent: replacing the bare-metal C and assembly of FP-RISC and QOS (30 December 2026)

Kind: intent. This records a direction and an order of work. It is not a specification and it changes no code. The line counts were taken on 30 December 2026 from the main branches of both repositories, tests and documents excluded. They are sizes to plan with, not exact figures.

This continues the [macro and ABI intent](2026-12-28-PHANTASM-MACROS-INTENT.md). Its M6c, M6d and M7 are the first steps of the work described here.

## Goal

Write the RISC-V bare-metal layer of FP-RISC and QOS in Phantasm and FP-RISC, so that no handwritten C or GNU assembly remains between the reset vector and the first FP-RISC actor on those targets.

Three languages share the work, and each piece goes to exactly one.

- FP-RISC takes logic: parsing, tables, protocol state, anything that can be an ordinary function over values.
- Phantasm takes what must be written at the level of registers: reset and trap entry, context save and restore, register-mapped devices, and the few routines whose calling convention is the point.
- C stays where a C toolchain or a C interface is the real dependency: hosted targets, vendor libraries and host tools.

## What exists today

| Area | Lines | Assembly | Reachable |
| --- | --- | --- | --- |
| FP-RISC `machine/virt`, `machine/tangnano20k` | 1,150 | 135 | yes |
| FP-RISC `machine/builtin` core (boot, traps, heap, reference counts) | 1,300 | 340 | yes, part by FP-RISC |
| FP-RISC `machine/builtin` ESP32-C3 and ESP32-P4 | 5,800 | 190 | drivers yes, radio no |
| QOS `hal/virt`, `hal/drivers`, `hal/classes`, `hal/link` | 4,100 | 0 | yes |
| QOS `hal/spectre`, `bsp/spectre-mpu`, `qos/native` | 4,700 | 480 | yes, less 560 lines of host tools |
| FP-RISC `runtime`, `compiler/cbits` | 10,400 | 0 | no |
| FP-RISC `machine/posix`, `machine/unix` | 4,000 | 185 | no |
| QOS `hal/unix`, `qos/portable`, `qos/appside`, loader, tools | 15,000 | 0 | no |

About 17,000 of roughly 47,000 lines sit on RISC-V bare metal. That is the ceiling. A realistic target is about 13,000 lines once the ESP32 radio glue and the host tools are set aside.

The other 30,000 lines run on AArch64 and x86-64 hosts or inside the compiler. Phantasm is RISC-V only and will not reach them. Reducing those is FP-RISC's own work.

## What Phantasm can do now

- Check and emit base integer RV32I and RV64I with typed loads and stores, structs, register layouts for devices, trap routines with three read-only CSRs, and macros.
- Call and be called by C under `ilp32` and `lp64`.
- Call and be called by FP-RISC with one to eight word-size integers under `fpr-raw-rv32-v1` and `fpr-raw-rv64-v1`, checked against a contract file.
- Refuse a clobbered saved register, an unbalanced stack and an unsaved return address.

The largest program written so far is a 70-line UART driver.

## What is missing

Each gap is listed with the first piece of C or assembly that needs it.

1. **Instructions.** Multiply and divide, atomics, general CSR read and write, `ecall`, `wfi` and `sfence.vma`. Needed by trap entry, the timer and any lock.
2. **Buffers across the boundary.** A pointer with a length, with the extent checked on both sides. Needed by the virtio block and network drivers, which are the two largest files in the QOS HAL.
3. **Trap and context under the FP-RISC profile.** The word profile refuses trap routines and cannot name `tp` or `gp`. Interrupt entry, the timer tick and the actor switch all need a full register frame and the runtime context pointer.
4. **Runtime values.** Tagged integers, records, heap cells, ownership and the runtime entry points for allocation and reference counts. This is M6c. Nothing that hands a value to an actor can be written without it.
5. **Images.** Sections, alignment, linker placement and reset code as checked source, not a separate linker script and `boot.s`.
6. **Stronger checks.** Declared clobbers across calls, worst stack depth, and access sequences for devices. This is M7. It is what makes the rewrite worth doing: a C driver replaced by unchecked assembly would be a loss.

## Order of work

Each step replaces one file or one small group, keeps the old one as a reference until its gate passes, and deletes it only then.

**Step 1. Leaf drivers under the C ABI.** Replace `uart16550.c`, the PLIC and timer handling, `virtio32.c` and the pin driver with Phantasm built for `ilp32` or `lp64`. Their callers stay in C. This needs none of the missing pieces except a few instructions, and it shows what the device checks catch. About 500 lines.

**Step 2. Boot and trap assembly.** Replace `machine.S`, `interrupt.S`, the Spectre `timer.S` and the actor `entry.S` files. Needs items 1, 3 and 5. About 950 lines, all of the handwritten assembly on RISC-V.

**Step 3. Buffers and the virtio drivers.** Design item 2, then replace `blk.c` and `net.c`. Move their queue and protocol logic into FP-RISC and keep only the register and ring access in Phantasm. About 1,700 lines of C, most of which should become FP-RISC.

**Step 4. Device classes and the link.** `hal/classes` and `hal/link` are mostly logic. Move them to FP-RISC, with Phantasm only at the port. About 1,650 lines.

**Step 5. Spectre-MPU board support.** SPI, SD card, display, RAM test and the surface code. The same split: FP-RISC for drawing and layout, Phantasm for the bus. About 2,700 lines. This is the first step that needs the board.

**Step 6. Heap and reference counts on bare metal.** `heap.c`, `arc.c` and `unsafe.c`, about 950 lines. Needs item 4. Decide first whether these belong in Phantasm or in FP-RISC with a few Phantasm leaves.

**Step 7. ESP32-C3 and ESP32-P4 drivers.** Console, GPIO, clock, flash and interrupt setup, about 1,500 lines. The Wi-Fi and Bluetooth glue stays in C, because it exists to satisfy the vendor libraries' C interface.

Steps 1 and 2 can start now. Steps 3 to 5 wait on the buffer design. Steps 6 and 7 wait on M6c.

## Gate for each replacement

- The image built with the new piece produces the same serial output as the reference under QEMU.
- Saved registers, the stack pointer and interrupt acknowledgement match the reference, checked by the test and not by reading.
- Text and data size are reported beside the reference. A larger image needs a stated reason.
- For anything on the timing path, instruction counts are reported beside the reference.
- QOS boots and runs its desktop workload twice in a row before a board run is attempted.
- The reference file is deleted in the same change that makes the new one the default, so there are never two live versions.

## What this does not cover

- Hosted targets on AArch64 and x86-64, and the portable runtime they share with RISC-V.
- The compiler's own C support code.
- Vendor radio libraries and the C glue they require.
- Host-side tools.
- Any change to the FP-RISC managed calling convention. Phantasm follows it through versioned profiles and does not define it.

## Open decisions

1. Whether the portable runtime is ever split so its RISC-V build can lose its C. Today the same files serve every target, so replacing them for one target would mean keeping two versions.
2. Who owns the heap and reference counts on bare metal: Phantasm, or FP-RISC with unsafe leaves.
3. The shape of a buffer at the boundary: two registers, or a pointer to a checked header.
4. Whether the trap profile is a third FP-RISC profile or an extension of the word profile.
5. Where device descriptions live, so the HDL address decoder, the Phantasm register layout and the FP-RISC binding read the same source.
6. How much of step 1 is worth doing before the checks of M7 exist, since its value is those checks.
