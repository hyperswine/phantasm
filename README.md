# Phantasm

A prototype Haskell checker and assembly emitter for little-endian RV64I.
The [original intent](https://github.com/hyperswine/fprisc/blob/80c0797a38277f198588d87455f677ec729b3d59/docs/2026-12-22-PHANTASM-INTENT.md)
sets the scope. The implementation uses only `base`, `containers` and `parsec`.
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

The CLI requires an explicit ABI. A successful `emit` writes assembly to
stdout. All three commands check the whole file first and fail with a
nonzero status on invalid input. The example declares an external print
routine and has no startup code. The execution test below supplies both.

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
a matching definition. Routines are local unless marked `export`. Labels
begin with a dot and are local to one routine. A line holds one declaration,
definition, label or instruction. Use `#` for comments.

- Arguments are comma-separated, with at most eight inputs in `a0` through
  `a7` and one result in `a0`. Write `none` for no inputs or no result.
  Optional `@register` annotations must agree with the selected ABI.
- `section rodata` and `section data` accept unsigned `u8`, `u32` and `u64`
  scalars in decimal or hexadecimal, and `array N u8` byte strings. Literals
  use printable ASCII with `\0`, `\n`, `\"` and `\\` escapes. Include a
  terminator explicitly. In `section bss` use `reserve` for zero-filled
  scalar or array storage. Objects are local, naturally aligned and laid
  out in source order within their section. The listing shows the padding.
- Instructions include `addi`, `add`, `andi`, `slli`, `srli`, `beq`,
  `jal zero`, `lbu`, `lw`, `lwu`, `ld` and stack `sd`. The only pseudos are
  `pseudo lla`, `pseudo call` and `pseudo ret`. The assembler and linker must
  use RV64I with compression and relaxation off. Each real instruction
  occupies four bytes. Address and call pairs occupy eight, and return
  occupies four. No prologue, spill or runtime check is inserted.
- `pseudo lla s0 <- &mystr` produces a typed address. A memory operand
  such as `0[s0]` uses a signed 12-bit byte displacement. On `*u32`,
  `lw` produces the sign-extended `u32` ABI representation and `lwu`
  produces a zero-extended `u64`. The checker will not substitute one
  for the other. See the [RISC-V psABI](https://riscv-non-isa.github.io/riscv-elf-psabi-doc/).
- `addi sp <- sp, -16` allocates a frame explicitly. Keep `sp` aligned to
  16 bytes. Save and restore whole registers using `sd` and `ld`. Slots
  are tracked relative to entry SP, so adjusting SP changes the offset
  needed to reach a save. Freeing a slot discards its contents.
- Calls invalidate `ra`, `a0`–`a7` and `t0`–`t6` before applying result
  facts. Every return must restore entry SP, `ra` and `s0`–`s11`. The
  checker revisits branches and loop back edges until incoming facts agree.
  Paths must have equal stack depth. A register or slot with conflicting
  facts is unavailable until rewritten.

The checker is conservative. It rejects unreachable instructions and
unsupported operations. It does not prove general memory bounds, alignment
of arbitrary pointers, aliasing, termination, external implementations or
the presence of a NUL terminator. Incoming stack arguments, general stores,
raw MMIO, traps, macros and a native ELF writer remain outside this prototype.

## Run the machine tests

The fixture uses Python 3, GNU `riscv64-unknown-elf-` binutils 2.43.1 and
`qemu-system-riscv64` 11.2.0. It rejects other tool versions for reproducibility.
Run Python with assertions enabled.

```sh
python3 test/rv64.py "$(cabal list-bin exe:phantasm)"
```

The test first checks the unchanged [hello example](examples/hello.ph).
Its link fixture exports the entry to a separate QEMU boot object. The
printer overwrites every temporary and argument register. The test checks
all 14 stored bytes, exactly 13 output bytes, SP, s0, s1, the instruction
count, relocations and final disassembly. At offsets `+0x7ff` and `+0x800`
from AUIPC, the high/low pairs must be `0, 2047` and `1, -2048`.
Inspect `build/rv64/hello.lst`, `object.txt` and `plus-*.txt` for the
pre-link listing, object and linked instructions respectively.

### Optional FP-RISC fixture

The experimental `fpr-raw-321` profile covers only unboxed 64-bit word
arguments and results. Build `fpr` in a checkout at
`80c0797a38277f198588d87455f677ec729b3d59`, then run

```sh
python3 test/interop.py "$(cabal list-bin exe:phantasm)" ../fprisc
```

The fixture checks the checkout revision and the compiler-generated
`.abirev`. [Phantasm](test/interop/bridge.ph) calls the exported
[FP-RISC](test/interop/word.fpr) `triple` function. In the other direction,
FP-RISC calls the raw I64 multiplication adapter supplied in Phantasm.
This is a link-time adapter test. Arbitrary callbacks, managed values,
ownership, actors and a general FP-RISC calling convention are untested.
The test exercises high bits, wraparound and register preservation. Inspect
`build/interop/interop.txt` for the linked code.
