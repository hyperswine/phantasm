# Intent: optional. The standalone build and RV64 fixture never invoke FP-RISC. It replaces
# test/interop.py. It catches a raw ABI that FP-RISC and Phantasm no longer agree on: the
# ABI revision, the call shapes, and a linked image in which each side calls the other and
# checks high bits, overflow and the saved registers.
#
# Run it from the repository root, with a built phantasm and an FP-RISC checkout at the
# pinned commit, built (`make fpr`):
#   sol test/interop.sol "$(cabal list-bin exe:phantasm)" ../fprisc
# It needs binutils 2.43.1 for riscv64-unknown-elf and QEMU 11.2.0, and writes build/interop.
R = use "riscv".

pin = "80c0797a38277f198588d87455f677ec729b3d59".
out = "build/interop".

check binary given =
  _ = R.versions Unit;
  _ = R.tool ["mkdir", "-p", out];
  # the compiler is told where it lives, so the path must not depend on the folder it runs in
  checkout = String.trim (R.tool ["sh", "-c", "cd \"$1\" && pwd -P", "sh", given]);
  _ = if String.trim (R.tool ["git", "-C", checkout, "rev-parse", "HEAD"]) != pin then error "Expected FP-RISC checkout at {pin}" else Unit;
  src = "test/interop";
  cache = "{String.trim (R.tool ["pwd", "-P"])}/{out}/cache";
  _ = R.toolIn "" [("FPR_HOME", checkout), ("FPR_PATH", checkout), ("XDG_CACHE_HOME", cache)]
    ["{checkout}/fpr", "compile", "--system=bare-metal", "--target=rv64",
     "--profile=builtin", "--raw", "--lib", "--export=triple:triple,productPlus:product_plus",
     "{src}/word.fpr", "{out}/word.s"];
  _ = R.need (String.trim (readPath "{out}/word.s.abirev") == "321") "the raw ABI revision is 321";
  asm = readPath "{out}/word.s";
  _ = R.need (String.contains "call fpr_fn__x24arc_x2eI64mul" asm) "the library calls the I64 multiply";
  _ = R.need (String.contains "(KWord KWord -> KWord)" asm and String.contains "(KWord -> KWord)" asm) "both exports have word shapes";
  _ = R.toolTo "{out}/bridge.s" [binary, "emit", "--abi", "fpr-raw-321", "{src}/bridge.ph"];
  _ = R.assemble "{out}/bridge.s" "{out}/bridge.o";
  _ = R.assemble "{out}/word.s" "{out}/word.o";
  _ = R.assemble "test/rv64/interop.s" "{out}/boot.o";
  ld = "{out}/interop.ld";
  _ = writeNow ld "ENTRY(_start)\nSECTIONS \{ .text 0x80000000 : \{ *(.text.boot) *(.text .text.*) } }\n";
  elf = "{out}/interop.elf";
  _ = R.tool ["{R.gnu}ld", "--no-relax", "--gc-sections", "-T", ld, "{out}/boot.o", "{out}/bridge.o", "{out}/word.o", "-o", elf];
  _ = R.toolTo "{out}/interop.txt" ["{R.gnu}objdump", "-d", "-M", "no-aliases", elf];
  dump = readPath "{out}/interop.txt";
  _ = R.need (String.contains "<fpr_fn__x24arc_x2eI64mul>" dump and String.contains "<triple>" dump) "the image holds the multiply and triple";
  _ = R.execute elf "";
  print "FP-RISC raw 321: both directions passed, including high bits, overflow, sp/s0/s1".

>! case args Unit of
    [binary, checkout] -> check binary checkout
  | _ -> (_ = IO.stderrText "usage: sol test/interop.sol PHANTASM FPRISC_CHECKOUT\n"; Script.exit 1).
