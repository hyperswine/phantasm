# Phantasm intent: AArch64, Cortex-M and Xtensa targets (30 December 2026)

Kind: intent, draft. This records a direction and an order of work. It is not a specification and it changes no code. No instruction for any of these targets has been parsed, checked, assembled or run. Facts about the Espressif parts were checked against Espressif's documentation on 30 December 2026 and are marked so. Other facts about the Arm and Xtensa instruction sets and calling conventions were written from memory and must be checked against the references at the end before any of them becomes a rule in the checker.

This continues the [original intent](2026-12-22-PHANTASM-INTENT.md) and the [macro and ABI intent](2026-12-28-PHANTASM-MACROS-INTENT.md). It is separate from the [C replacement intent](2026-12-30-C-REPLACEMENT-INTENT.md), which stays RISC-V only and comes first.

## Goal

Let one Phantasm source language, one macro system and one checking method serve more than one instruction set. Each target keeps the rule that one source instruction is one target instruction, and each target's calling convention and privileged state are checked, not assumed.

The targets considered, in the order proposed:

1. AArch64, the 64-bit Arm instruction set.
2. Cortex-M, the 32-bit Arm microcontroller profile, in Thumb-2.
3. Xtensa LX7 under the `call0` convention, for the main cores of the ESP32-S3.
4. Classic 32-bit Arm (Cortex-A and Cortex-R in A32). Described here, not planned.

## Whether to do this at all

The C replacement intent counts about 17,000 lines of bare-metal RISC-V code that Phantasm can reach, and says the remaining 30,000 lines run on AArch64 and x86-64 hosts where a C toolchain or C interface is the real dependency. A new target does not change that second number by existing. It needs its own reason.

Candidate reasons, each to be confirmed before the matching step starts:

- **AArch64.** A bare-metal Raspberry Pi 4B or QEMU `virt` port of QOS, or the context-switch and entry assembly of the hosted FP-RISC runtime on Arm. FP-RISC already compiles to AArch64, so calls in both directions can be tested.
- **Cortex-M.** A board the project wants to run that has no RISC-V core. None is in use today as far as this draft knows.
- **Xtensa.** The ESP32-S3 main cores. FP-RISC has no Xtensa backend, so Phantasm there would stand alone or sit beside C.

If none of these is wanted, the right amount of this intent to build is none. The Espressif parts that are already RISC-V (see T1) cost nothing new.

## What stays

Everything listed under "What stays" in the macro intent holds on every target. In particular:

- One real source instruction maps to one target instruction. Pseudos are explicit and the listing shows what they become.
- An operand that does not fit is refused. No sequence is synthesized without saying so.
- No hidden prologue, spill, literal, width change or veneer.
- Macros, layouts, entry contracts, the expansion listing and the size totals mean the same thing on every target.
- Physical registers are written by name. A macro written for one target does not run on another, because the registers and mnemonics differ. Only layouts and macros that take every register and mnemonic as arguments are portable.

## What is shared and what is per target

Today the RISC-V instruction set is built into the syntax tree (`Op`, the load, store, immediate, binary and branch families), the checker's transfer function, the ABI tables and the emitter. About 1,240 lines of Haskell hold all of it.

| Shared core | Per target |
| --- | --- |
| Lines, sections, data, layouts, devices | Register names, classes and views |
| Macro parsing, expansion, hygiene, limits | Instruction forms and operand ranges |
| Facts about values, joins, the worklist | Transfer function for each instruction |
| Stack depth and slot tracking | Which instructions move the stack pointer, and how |
| Entry contracts as a shape | Calling conventions: argument, result, saved and reserved registers, stack alignment |
| Listing, effects, size totals | Instruction sizes, relocations and pseudo expansions |
| Editor index, hover, diagnostics | Mnemonic tables for completion and highlighting |
| The join model in Sol | Access and return models for that target |

The core should be judged by how little the third target adds to it. If a target needs a change in the shared column, that change is reviewed against every existing target.

## New things the checker must model

These do not exist on RISC-V. Each is a new kind of fact or rule, with rejections and good controls like the existing ones.

1. **Condition flags (both Arm targets).** A compare sets flags and a later branch reads them. Flags become one more piece of state: set by a named line, unknown at entry and after any call, and unavailable after a join whose predecessors disagree. A conditional branch on unknown flags is refused. Only instruction forms that say they set flags may set them. In Thumb, the short encodings of several arithmetic instructions set flags, so the source must spell `adds` or `add` and the emitted encoding must match.
2. **Register views (AArch64).** `w0` is the low half of `x0`, and a write to `w0` zeroes the high half. This fits the existing typed widths: a `w` write produces a `u32` fact about the whole register.
3. **Addressing with writeback and pairs (Arm).** `stp` and `ldp` move two registers, and the pre-index and post-index forms change the base register. Stack tracking must accept these on `sp`, since standard prologues use them. A proposal: allow writeback only on `sp` at first, and treat any other base as an ordinary register update.
4. **The program counter as a register (32-bit Arm).** A write to `pc` is a jump, and `pop {..., pc}` is a return. Proposal: accept `pc` only in named return and branch forms, and refuse it as a general operand.
5. **Conditional execution (32-bit Arm).** Thumb-2 `it` blocks and A32 condition suffixes make a non-branch instruction conditional. Proposal: refuse both at first. Conditional branches are enough for the first drivers.
6. **Literals (32-bit Arm, Xtensa).** A constant that does not fit an instruction is loaded from a nearby literal pool. To keep the mapping visible, the literal is a declared data item and the load names it. The assembler's automatic pool is not used.
7. **Scratch registers at exception entry (Xtensa, AArch64).** The handler starts with every general register live. A trap contract must show how the first scratch register is obtained and that it is restored before the return.
8. **Interrupt levels (Xtensa).** A handler belongs to a level, and each level has its own saved program counter, saved status and return instruction. A trap contract declares its level, and the checker requires the matching return.
9. **Mixed instruction sizes (Thumb-2, Xtensa).** Listing offsets stay exact only if the source fixes the size of each instruction. Proposal: the narrow and wide forms are distinct mnemonics in Phantasm, and the assembler is told not to choose or transform.

## Target notes

### AArch64

- Every instruction is 4 bytes. Register 31 is the zero register in some instructions and the stack pointer in others, so the two are separate names in Phantasm and each form accepts only the one it encodes.
- Standard convention (AAPCS64): arguments and result in `x0` to `x7`, `x19` to `x28` preserved, `x29` frame pointer, `x30` return address, `x18` reserved on some platforms, stack aligned to 16 bytes.
- Addresses are formed by `adrp` and an `add` of the low 12 bits. This is the same two-row pseudo with two relocations as the RISC-V `lla`.
- Immediate forms are irregular: 12-bit unsigned with an optional shift for arithmetic, bitmask patterns for logic, and 16-bit chunks for `movz` and `movk`. Load and store offsets are unsigned and scaled by the access size, or signed 9-bit unscaled.
- Branch ranges: about 128 MiB for `b` and `bl`, 1 MiB for conditional and compare-and-branch forms, 32 KiB for test-bit branches.
- System registers are read and written with `mrs` and `msr`. An exception saves the return address and status in `ELR_ELn` and `SPSR_ELn`, and returns with `eret`. Interrupt masking is the `DAIF` bits. The existing `irq_save` and `irq_restore` pseudos and the trap contract map onto these.
- Only ELF output at first. Apple's assembler uses different relocation spelling and symbol prefixes, so a native macOS run is a later, separate step.

Illustrative only. This does not parse.

```text
export first_byte : entry (x0 : *u8) -> (x0 : u8)
first_byte:
  ldrb w0 <- 0[x0]
  pseudo ret
```

### Cortex-M (Thumb-2)

- Instructions are 2 or 4 bytes. Function addresses carry the Thumb bit.
- Standard convention (AAPCS32): arguments and result in `r0` to `r3`, `r4` to `r11` preserved, `r12` scratch, `sp`, `lr`, `pc`, stack aligned to 8 bytes at public entries.
- On an exception the processor itself pushes `r0` to `r3`, `r12`, `lr`, the return address and the status word, and the handler returns by loading a special value into `pc`. A handler is therefore close to an ordinary entry. The trap contract is: no arguments, no result, the saved registers preserved, and a return through `lr`.
- Most system control (interrupt controller, system control block, timer) is memory-mapped. It fits the existing `registers`, `device` and `mmio` declarations with no new syntax. Interrupt masking uses `cpsid`, `cpsie` and the mask registers through `mrs` and `msr`.
- The smallest cores (Cortex-M0 class) have a much smaller instruction set than Thumb-2. Pick one profile first and name it in the target.

### Xtensa LX7, `call0`

- Instructions are 3 bytes, with 2-byte narrow forms. There is no zero register.
- `call0` convention: return address in `a0`, stack pointer `a1`, arguments in `a2` to `a7`, result in `a2`, `a12` to `a15` preserved. The windowed convention, where register names shift on each call, is out of scope.
- Immediates and offsets are narrow and unsigned in places: byte loads are unsigned only, load offsets are unsigned and scaled, and larger constants come from a literal with `l32r`.
- Special registers are read, written and swapped with `rsr`, `wsr` and `xsr`. A level-1 exception returns with `rfe`, and a level-N interrupt with `rfi N`. Some writes take effect only after a sync instruction, which the checker can require.
- The assembler rewrites out-of-range branches and picks narrow forms unless told not to. Phantasm must turn that off and check ranges itself.

Checked against Espressif's documentation for the ESP32-S3:

- ESP-IDF handles interrupt levels 1 to 3 itself. Levels 4 and 5 are the high-priority levels and may be written in assembly. Level 4 is normally used by ESP-IDF's debug logic, and level 5 is free to use.
- The documented level-5 handler recovers its scratch register from `EXCSAVE_5` and ends with `rfi 5`. A high-priority handler must not call C code.
- Not confirmed: whether ESP-IDF can be built for `call0` on this part. This draft assumes it is built for the windowed convention, so a `call0` routine cannot be called from its C code without a shim. That leaves two uses: a level-5 handler under ESP-IDF, which calls nothing, and bare metal without ESP-IDF.

### Classic 32-bit Arm (not planned)

Processor modes with their own banked `sp` and `lr`, system control through coprocessor instructions, a condition on every instruction, and exception returns that depend on the exception type. Each is tractable, but together they are the most work for the least expected use. Revisit only if a board needs it.

## Order of work

Each step has a gate. A step that fails its gate is fixed or dropped before the next starts.

**T0. Split the core from RISC-V.** Move the RISC-V instruction forms, registers, transfer rules, ABI tables and emission behind one target interface. No new target and no language change.
Gate: assembly and listing output for every example and fixture is byte-identical to the commit before the split, and every existing suite passes.

**T1. Espressif parts that are already RISC-V.** No new backend. The ESP32-P4, C3 and C6 are RISC-V throughout and are covered by the C replacement intent. The ESP32-S3's low-power coprocessor is RV32IMC (checked), takes assembly sources, and holds programs of at most 8 KiB (checked).
Gate: one `ilp32` routine built into an ESP-IDF low-power program runs on an S3 board and its result is read back by the main core.

**T2. AArch64 integer subset under AAPCS64.** Loads, stores, arithmetic, compares and flags, branches, `adrp` pairs, calls and returns, `stp` and `ldp` on the stack.
Gate: a hello program runs under QEMU `virt`. C calls Phantasm and Phantasm calls C with arguments, results and preserved registers verified. Rejections cover stale flags, a flag join that disagrees, an unsaved `x30`, a clobbered `x19` and a misaligned stack, each with a good control. Listing offsets match the disassembly.

**T3. AArch64 exceptions and FP-RISC.** System register access, the vector table, `eret`, interrupt masking. Then a versioned word profile against FP-RISC's AArch64 output, as M6a did for RV64.
Gate: a timer or software interrupt is taken and returned from under QEMU with every register verified. Both call directions pass against a pinned FP-RISC.

**T4. Cortex-M.** The Thumb-2 subset for one named profile, AAPCS32, an exception handler, and a memory-mapped device.
Gate: a UART program and an interrupt run under `qemu-system-arm` on a Cortex-M machine model, with the same rejection families as T2.

**T5. Xtensa `call0`.** The integer subset, declared literals, and a level-5 handler.
Gate: calls verified in both directions against C built for `call0` in an emulator, then a level-5 interrupt counted on an S3 board under ESP-IDF.

T2 is the test of the split. If AArch64 needs many changes in the shared core, stop and rework T0 before going on. T4 and T5 are independent of each other and of T3.

## Tools

Tests stay Sol scripts, pinned to tool versions, as the RISC-V ones are.

| Target | Present on the development Mac on 30 December 2026 | Missing |
| --- | --- | --- |
| RISC-V | binutils, QEMU | |
| AArch64 | `qemu-system-aarch64` | an ELF `as`, `ld` and `objdump` for AArch64 |
| Cortex-M | `qemu-system-arm` | `arm-none-eabi` binutils |
| Xtensa | `qemu-system-xtensa` | Espressif's `xtensa-esp32s3-elf` binutils. Whether the installed QEMU models the ESP32-S3 is not checked. Espressif maintains a QEMU fork that does. |

## What this does not cover

- x86-64.
- The Xtensa windowed convention.
- Floating point and vector registers on any target.
- Compressed RISC-V instructions, which remain a RISC-V question.
- Portable source. A routine is written for one target.
- Any change to how FP-RISC generates code for these targets.

## Open decisions

1. Which target, if any, has a real user. T0 is only worth its risk if at least one does.
2. How a target is selected: a `--target` option beside `--abi`, or profile names that imply the target, such as `aapcs64`.
3. Whether one source file may hold routines for two targets, for example an S3 main-core handler beside its low-power coprocessor code. This draft assumes not.
4. The spelling of writeback addressing and of register pairs, which must fit the existing `<-` and bracket forms.
5. Whether a declared literal is ordinary read-only data with a placement rule, or a new declaration.
6. Whether flags are a fact in the existing join model or a second small model in Sol.
7. Whether narrow and wide forms are separate mnemonics, or one mnemonic with a required size suffix.
8. Which Cortex-M profile comes first.
9. Whether T3's FP-RISC profile shares the contract file format of the RISC-V word profiles.

## References

To read before the matching step. None was consulted for this draft except the two Espressif pages.

- [Arm A-profile A64 instruction set](https://developer.arm.com/documentation/ddi0602/latest/)
- [Procedure Call Standard for the Arm 64-bit Architecture (AAPCS64)](https://github.com/ARM-software/abi-aa/blob/main/aapcs64/aapcs64.rst)
- [Procedure Call Standard for the Arm Architecture (AAPCS32)](https://github.com/ARM-software/abi-aa/blob/main/aapcs32/aapcs32.rst)
- [Armv7-M Architecture Reference Manual](https://developer.arm.com/documentation/ddi0403/latest/)
- Xtensa Instruction Set Architecture Reference Manual (Cadence)
- [ESP-IDF: high-priority interrupts on the ESP32-S3](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-guides/hlinterrupts.html)
- [ESP-IDF: ULP RISC-V coprocessor on the ESP32-S3](https://docs.espressif.com/projects/esp-idf/en/latest/esp32s3/api-reference/system/ulp-risc-v.html)
