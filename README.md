# Phantasm

A prototype Haskell checker and assembly emitter for little-endian RV32I and RV64I.
[MIT licensed](LICENSE).
The [original intent](docs/2026-12-22-PHANTASM-INTENT.md)
sets the scope. The checker and CLI use only `base`, `containers` and `parsec`.
The optional [JavaScript language server and VS Code client](docs/2026-12-22-LANGUAGE-SERVER.md)
provide syntax and semantic highlighting, navigation, hover and completion.
The editor sends unsaved buffers to `phantasm check` for deeper diagnostics.
Their tests are Sol scripts now, run after `npm ci` in `editors/vscode`:
`sol test/lsp.sol "$(cabal list-bin exe:phantasm)"` talks to the server over pipes, and
`sol test/vscode.sol "$(cabal list-bin exe:phantasm)" [VSIX]` opens a temporary VS Code window.
FP-RISC, QOS and a target runtime are all optional.

## Try it

Tested with GHC 9.8.2 and cabal-install 3.16.1.0.

```sh
cabal build
cabal test --test-show-details=direct
ph="$(cabal list-bin exe:phantasm)"
"$ph" check --abi lp64 examples/hello.ph
"$ph" listing --abi lp64 examples/hello.ph
"$ph" emit --abi lp64 examples/hello.ph > hello.s
riscv64-unknown-elf-as -march=rv64i -mabi=lp64 -mno-relax hello.s -o hello.o
riscv64-unknown-elf-objdump -dr -M no-aliases hello.o
```

The CLI requires an explicit ABI. Use `ilp32` for RV32 and `lp64` for RV64.
FP-RISC word libraries use `fpr-raw-rv32-v1` or `fpr-raw-rv64-v1`. A successful `emit` writes assembly to
stdout. Pass `-` as the filename to read standard input. All three commands check the whole file first and fail with a
nonzero status on invalid input. The example declares an external print
routine and has no startup code. The execution test below supplies both.

## Macros and explicit layouts

A macro binds quoted parameters and expands ordinary instructions in the caller.
Use physical registers explicitly. The checker verifies the expanded program.

```text
load_at : macro Load Reg Reg Val
load_at 'op 'dst 'base 'off =
  'op 'dst <- 'off['base]

layout Pair =
  field tag : u8 @0
  pad 3
  field count : u32 @4

section text
read_word : *u32 -> u32
read_word =
  load_at lw a0 a0 0
  pseudo ret
```

Try `phantasm listing --abi lp64 examples/qos-virt.ph` to inspect register
effects, byte counts, and definition and invocation lines. See the
[macro intent](docs/2026-12-28-PHANTASM-MACROS-INTENT.md) for the operand
kinds, local labels, nesting limits and layout rules. Hover over a macro call in
the [editor](docs/2026-12-22-LANGUAGE-SERVER.md) to see the checked expansion.
Each `macro-total` row counts all nested code inclusively and only directly
emitted code exclusively. Use exclusive counts when adding across macros.

## Entry contracts

An entry binds argument registers in order from `a0` to `a7`. The result is
either `()` or a single `a0` binding. For example, a macro can emit checked
symbols in the text section.

```text
reader : macro Ident
reader 'fn =
  export 'fn : entry (a0 : *u8) -> (a0 : u8)
  'fn:
  lbu a0 <- 0[a0]
  pseudo ret

section text
reader first_byte
```

Omit `export` for a local entry. Put the matching label immediately after
its contract in the same expansion. An `extern` has only a contract.
A `trap` requires `entry () -> ()`, the Zicsr extension and a trap return.
The checker applies the same rules to entries and ordinary routines.
Branch labels are local to each entry, including when one macro emits several.

## Reading a routine

```text
section text
export first_byte : *u8@a0 -> u8@a0
first_byte =
  lbu a0 <- 0[a0]
  pseudo ret
```

A pointer arrives in `a0` and the unsigned byte leaves in the same register.
Use `extern` on a signature for a trusted external routine. Otherwise supply
a matching definition. Routines are local unless marked `export`. Branch labels
begin with a dot and are local to one routine. A line holds one declaration,
definition, label or instruction. Use `#` for comments.

- Arguments are comma-separated, with at most eight inputs in `a0` through
  `a7` and one result in `a0`. Write `none` for no inputs or no result.
  Optional `@register` annotations must agree with the selected ABI.
- `section rodata` and `section data` accept unsigned `u8`, `u16`, `u32` and (on RV64) `u64`
  scalars in decimal or hexadecimal, and `array N u8` byte strings. Literals
  use printable ASCII with `\0`, `\n`, `\"` and `\\` escapes. Include a
  terminator explicitly. In `section bss` use `reserve` for zero-filled
  scalar or array storage. Objects are local, naturally aligned and laid
  out in source order within their section. The listing shows the padding.
- The supported integer subset includes `lui`, `add`, `sub`, `xor`, `or`,
  `and`, `sll`, `srl`, `sra`, `slt`, `sltu`, their immediate forms where
  defined, RV64 word operations, all six conditional branches, `jal zero`,
  signed and unsigned loads, stores and `fence iorw, iorw`. Use `pseudo lla`,
  `pseudo call` and `pseudo ret` for addresses and procedure transfers.
  Other extensions, indirect calls and arbitrary CSR writes are unsupported.
  Use the selected ISA with compression and relaxation off. Each real
  instruction occupies four bytes. The listing expands every pseudo.
  No prologue, spill, fence or runtime check is inserted.
- `pseudo lla s0 <- &mystr` produces a typed address. A memory operand
  such as `0[s0]` uses a signed 12-bit byte displacement. On `*u32`,
  `lw` produces the sign-extended `u32` ABI representation and `lwu`
  produces a zero-extended `u64`. The checker will not substitute one
  for the other. See the [RISC-V psABI](https://riscv-non-isa.github.io/riscv-elf-psabi-doc/).
- `addi sp <- sp, -16` allocates a frame explicitly. Keep `sp` aligned to
  16 bytes. Save and restore whole registers using `sd` and `ld` on RV64\n  or `sw` and `lw` on RV32. Slots
  are tracked relative to entry SP, so adjusting SP changes the offset
  needed to reach a save. Freeing a slot discards its contents.
- Calls invalidate `ra`, `a0`–`a7` and `t0`–`t6` before applying result
  facts. Every return must restore entry SP, `ra` and `s0`–`s11`. The
  checker revisits branches and loop back edges until incoming facts agree.
  Paths must have equal stack depth. A register or slot with conflicting
  facts is unavailable until rewritten.

## Memory and peripheral contracts

```text
struct Counts = { last: u8, calls: u32, irqs: u16 }
registers Uart = { data: u8 @0 wo, lsr: u8 @5 ro }
device con0 : Uart = 0x10000000

section text
export report : *mut Counts, u8 -> none
report =
  sb Counts.last[a0] <- a1
  pseudo mmio t0 <- &con0
  .wait:
    mmio lbu t1 <- Uart.lsr[t0]
    andi t1 <- t1, 32
    beq t1, zero, .wait
  mmio sb Uart.data[t0] <- a1
  fence iorw, iorw
  pseudo ret
```

- The listing gives byte offsets 0, 4 and 8 for `Counts`, with three bytes
  of internal padding and two trailing bytes. The stride is 12. Fields
  are unsigned scalars. An optional `@offset` must respect natural
  alignment and declaration order. Reserve records in `bss`. Member
  accesses require a matching qualified name, width and encodable offset.
- `*T` permits reads. `*mut T` also permits writes. A writable pointer can
  be passed as read-only. `pseudo lla` infers permissions from the section.
  Numeric displacements and aligned `addi` cursor steps are for scalar
  pointers only. Stores take the low bits selected by the mnemonic.
- `registers` fields require `ro`, `wo` or `rw`. `device` declares an
  aligned physical base. The checker rejects overlapping device ranges
  in one file. `pseudo mmio` emits LUI and ADDI, including signed-low
  carry. The prototype accepts bases up to `0x7ffff7ff` and device
  ranges below 2 GiB. A device pointer requires `mmio` on every access.
  Device addresses, permissions and ordering requirements must match
  the board. The programmer supplies any required fences explicitly.

## Interrupts and machine traps

Add `extension zicsr` to opt into the machine-mode instructions and
assemble with `-march=rv64i_zicsr` or `-march=rv32i_zicsr`.
[The virt example](examples/virt-trap.ph) has both contracts.

- `pseudo irq_save t2` clears MIE with CSRRCI and masks the saved value
  down to bit 3 with ANDI. `pseudo irq_restore t2` uses CSRRS to restore
  that bit. The checker reserves the register until restoration. It
  rejects copies, overwrites, spills, calls or another save while live.
  All paths into a join must agree on the outstanding save and each
  ordinary return must discharge it. This protects only local interrupt
  state under the assumption that nothing else changes MIE.
- `trap vector : none -> none` exports a direct machine trap entry.
  Every `mret` requires the original SP, return address, saved registers,
  argument registers and temporaries. The handler can read `mcause`,
  `mepc` and `mtval` and explicitly write `mepc`. Ordinary returns,
  ordinary calls into the vector, nested masking and calls out are
  rejected. The interrupted context must provide an aligned usable stack.
  See the [machine status specification](https://docs.riscv.org/reference/isa/v20240411/_attachments/riscv-privileged.pdf#page=31)
  and [CSR operations](https://docs.riscv.org/reference/isa/v20260120/unpriv/zicsr.html).

These are static checks on reachable paths. They do not establish memory
bounds, arbitrary pointer alignment, non-aliasing, correct trap causes or
resume PCs, termination, inter-hart exclusion or external implementations.
Incoming stack arguments, nested records and a native ELF writer remain
outside this prototype.

## Run the machine tests

The fixture is a Sol script (`sol` from the FP-RISC toolchain, 0.24 or
later), run from the repository root. It uses GNU `riscv64-unknown-elf-`
binutils 2.43.1 and `qemu-system-riscv64` 11.2.0, and rejects other tool
versions for reproducibility.

```sh
sol test/rv64.sol "$(cabal list-bin exe:phantasm)"
```

The test first checks the unchanged [hello example](examples/hello.ph).
Its link fixture exports the entry to a separate QEMU boot object. The
printer overwrites every temporary and argument register. The test checks
all 14 stored bytes, exactly 13 output bytes, SP, s0, s1, the instruction
count, relocations and final disassembly. At offsets `+0x7ff` and `+0x800`
from AUIPC, the high/low pairs must be `0, 2047` and `1, -2048`.
Inspect `build/rv64/hello.lst`, `object.txt` and `plus-*.txt` for the
pre-link listing, object and linked instructions respectively.

### RV32, trap and optional QOS firmware tests

```sh
ph="$(cabal list-bin exe:phantasm)"
sol test/firmware.sol "$ph"
# Include the QOS driver test with a sibling checkout
sol test/firmware.sol "$ph" ../qos
```

The standalone run additionally needs `qemu-system-riscv32`. It checks
the arithmetic and branch sequences against disassembly on both targets,
runs [hello32](examples/hello32.ph) under ILP32, then triggers a machine
ECALL and a hart 0 software interrupt on RV64 virt. The boot stub checks
the padded counters, saved register values, stack and the prior interrupt
enable bit in both states.

The QOS run uses `riscv64-unknown-elf-gcc` (tested with 14.2.0) and the
[QOS virt board and HAL at ab517015af76](https://github.com/hyperswine/qos/tree/ab517015af763788ea11533a744ae7fe01880346).
It verifies the pinned driver inputs and board address, then builds a
small freestanding firmware ELF. [Phantasm](examples/qos-virt.ph) calls
the [console adapter](test/firmware/qos.c). QOS's unmodified `uart16550_ops`
calls back into the checked `uart_read` and `uart_write` register routines.
The test expects exactly 16 UART bytes including the newline and a successful
exit. Inspect `build/qos-virt/checked.lst`, `linked.txt` and `virt.elf`.
This exercises the native console boundary under QEMU. The full OS, SDK
and physical boards are outside this test.

### RV32 and RV64 integer interoperability

Use a sibling FP-RISC checkout supporting `--raw-word-v1`. Build both
tools and run the two-direction [Sol fixture](test/word_abi.sol).

```sh
make -C ../fprisc fpr
cabal build exe:phantasm
ph="$(cabal list-bin exe:phantasm)"
sol test/word_abi.sol "$ph" ../fprisc
```

The fixture uses GNU RISC-V binutils 2.43.1 and QEMU 11.2.0. It builds
both machine images from current source. Inspect the assembly, contracts
and linked disassembly in `build/word-v1/rv32` and `build/word-v1/rv64`.
For example, to check the RV32 side again after the test, run

```sh
"$ph" check --abi fpr-raw-rv32-v1 --contract build/word-v1/rv32/word.s.wordabi test/word-v1/bridge32.ph
```

The [M6 intent](docs/2026-12-28-PHANTASM-MACROS-INTENT.md#m6-builtin-abi)
describes the integer subset and remaining runtime work. The optional
`--contract` argument works with check, listing and emit. Without it only
the Phantasm side is checked. Keep using ilp32 or lp64 for ordinary firmware.

### Legacy pinned FP-RISC fixture

The experimental `fpr-raw-321` profile covers only unboxed 64-bit word
arguments and results. Build `fpr` in a checkout at
`80c0797a38277f198588d87455f677ec729b3d59`, then run

```sh
sol test/interop.sol "$(cabal list-bin exe:phantasm)" ../fprisc
```

The fixture checks the checkout revision and the compiler-generated
`.abirev`. [Phantasm](test/interop/bridge.ph) calls the exported
[FP-RISC](test/interop/word.fpr) `triple` function. In the other direction,
FP-RISC calls the raw I64 multiplication adapter supplied in Phantasm.
This is a link-time adapter test. Arbitrary callbacks, managed values,
ownership, actors and a general FP-RISC calling convention are untested.
The test exercises high bits, wraparound and register preservation. Inspect
`build/interop/interop.txt` for the linked code.

### Optional type model checks

The [Sol models](models/README.md) check control-flow joins and memory
access rules. The test driver also compares 32 return plans, 880 memory accesses
and every ordered pair of the 13-fact join model with the Phantasm checker.

## Scripting

Scripts around this project (build, test, release and other tooling) are written in [Sol](https://github.com/hyperswine/fprisc), the scripting language of the FP-RISC toolchain, and run with `sol script.sol`. Write new scripts in Sol only: no new Bash or Python scripts.
