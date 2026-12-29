# Intent: verify the unlinked object, both signed-low placements and actual RV64 execution.
# It replaces test/rv64.py. It catches wrong scalar layout or byte order, a wrong or missing
# relocation in the object, a HI/LO pair that breaks when the low part turns negative
# (+0x7ff against +0x800), and an image that does not print the exact text.
#
# Run it from the repository root, with the path of a built phantasm:
#   sol test/rv64.sol "$(cabal list-bin exe:phantasm)"
# It needs binutils 2.43.1 for riscv64-unknown-elf and QEMU 11.2.0, and writes build/rv64.
R = use "riscv".

out = "build/rv64".

storage binary =
  source = "{out}/storage.ph";
  _ = writeNow source "section data
one : u8
one = 7
word : u64
word = 0x8877665544332211
tail : u32
tail = 0xaabbccdd
section bss
scratch : array 16 u8
scratch = reserve
";
  listing = R.tool [binary, "listing", "--abi", "lp64", source];
  _ = R.need (String.contains ".data+0x8 word  size=8 align=8 padding=7" listing) "the listing places word at .data+0x8 after 7 bytes of padding";
  _ = R.need (String.contains ".bss+0x0 scratch  size=16" listing) "the listing places scratch at .bss+0x0";
  _ = R.toolTo "{out}/storage.s" [binary, "emit", "--abi", "lp64", source];
  _ = R.assemble "{out}/storage.s" "{out}/storage.o";
  _ = R.tool ["{R.gnu}objcopy", "-O", "binary", "-j", ".data", "{out}/storage.o", "{out}/data"];
  _ = R.need (R.hexOf "{out}/data" == "07000000000000001122334455667788ddccbbaa") "the bytes of .data";
  sections = R.tool ["{R.gnu}objdump", "-h", "{out}/storage.o"];
  _ = R.need (R.found "\\.bss[[:space:]]+0*10[[:space:]]" sections) ".bss is 16 bytes";
  print "Verified scalar byte order, padding, data and zero-fill size".

# One placement of .rodata: `delta` bytes past the instruction pair that addresses it.
placement entry = case entry of (delta, hi, lo) ->
  prefix = "{out}/plus-{R.toHex delta}";
  ld = "{prefix}.ld";
  elf = "{prefix}.elf";
  _ = writeNow ld "ENTRY(_start)
SECTIONS \{
  .boot 0x80000000 : \{ *(.text.boot) }
  .text 0x80000200 : \{ *(.text) }
  .rodata 0x{R.toHex (2147484172 + delta)} : \{ *(.rodata) }
}
";
  _ = R.tool ["{R.gnu}ld", "--no-relax", "-T", ld, "{out}/boot.o", "{out}/hello.o", "-o", elf];
  dump = R.tool ["{R.gnu}objdump", "-d", "-M", "no-aliases", elf];
  _ = writeNow "{prefix}.txt" dump;
  symbol = (fn name -> case List.filter (fn fields -> List.len fields == 3 and List.drop 2 fields == [name]) (List.map String.words (String.lines (R.tool ["{R.gnu}nm", elf]))) of
      (address :: _) :: _ -> R.hexValue address
    | _ -> error "no symbol {name} in {elf}");
  _ = R.need (symbol "mystr" - (symbol "myroutine" + 12) == delta) "mystr is {delta} bytes past the pair";
  _ = R.need (R.found "8000020c:.*auipc[[:space:]]+s0,0x{hi}{R.edge}" dump) "auipc s0,0x{hi} at 8000020c";
  _ = R.need (R.found "80000210:.*addi[[:space:]]+s0,s0,{lo}{R.edge}" dump) "addi s0,s0,{lo} at 80000210";
  _ = R.execute elf R.expected;
  print "+0x{R.toHex delta}: high {hi}, low {lo}, exact 13-byte output, preserved stack and s0/s1".

check binary =
  _ = R.versions Unit;
  _ = R.tool ["mkdir", "-p", out];
  _ = storage binary;
  example = "examples/hello.ph";
  # Check the literal intent example unchanged. Export its entry only
  # in the harness so a separate boot object can link to it.
  _ = R.tool [binary, "check", "--abi", "lp64", example];
  src = "{out}/hello.ph";
  _ = writeNow src (String.replace "myroutine :" "export myroutine :" (readPath example));
  _ = R.toolTo "{out}/hello.s" [binary, "emit", "--abi", "lp64", src];
  _ = R.toolTo "{out}/hello.lst" [binary, "listing", "--abi", "lp64", src];
  _ = R.assemble "{out}/hello.s" "{out}/hello.o";
  _ = R.assemble "test/rv64/boot.s" "{out}/boot.o";
  obj = R.tool ["{R.gnu}objdump", "-dr", "-M", "no-aliases", "{out}/hello.o"];
  _ = writeNow "{out}/object.txt" obj;
  _ = R.need (R.found "c:[[:space:]]+R_RISCV_PCREL_HI20[[:space:]]+mystr{R.edge}" obj) "a PCREL_HI20 to mystr at c";
  anchor = case R.captures "^0+c <(\\.Lhi_[0-9]+)>:" obj of name :: _ -> name | [] -> error "check failed: no .Lhi label at c";
  _ = R.need (R.found "10:[[:space:]]+R_RISCV_PCREL_LO12_I[[:space:]]+{String.replace "." "\\." anchor}([[:space:]]|$)" obj) "a PCREL_LO12_I to {anchor} at 10";
  _ = R.need (R.found "1c:[[:space:]]+R_RISCV_CALL_PLT[[:space:]]+print_byte" obj) "a CALL_PLT to print_byte at 1c";
  _ = R.need (not (String.contains "R_RISCV_RELAX" obj)) "no relaxation relocations";
  _ = R.need (R.countOf "^[[:space:]]*[a-f0-9]+:[[:space:]]+[a-f0-9]\{8}[[:space:]]" obj == "15") "15 instructions";
  _ = R.tool ["{R.gnu}objcopy", "-O", "binary", "-j", ".rodata", "{out}/hello.o", "{out}/bytes"];
  _ = R.need (R.hexOf "{out}/bytes" == "68656c6c6f2c20776f726c642100") "the bytes of .rodata: the text and a zero";
  _ = List.map placement [(2047, 0, 2047), (2048, 1, -2048)];
  Unit.

>! case args Unit of
    [binary] -> check binary
  | _ -> (_ = IO.stderrText "usage: sol test/rv64.sol PHANTASM\n"; Script.exit 1).
