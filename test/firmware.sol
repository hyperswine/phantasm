# Intent: standalone machine tests. It replaces test/firmware.py. It catches an instruction
# encoded as another (every RV32I and RV64I arithmetic, branch and return opcode is compared
# with binutils' disassembly, shifts at their largest amount), macro expansions that are not
# deterministic or whose labels and HI/LO pairs do not link, and firmware examples that do
# not print the exact text under QEMU. With a QOS checkout it also links the real console
# driver and compares the macro version with the handwritten one after relocation.
#
# Run it from the repository root, with the path of a built phantasm:
#   sol test/firmware.sol "$(cabal list-bin exe:phantasm)" [QOS_CHECKOUT]
# It needs binutils 2.43.1 for riscv64-unknown-elf and QEMU 11.2.0, and writes under build/.
R = use "riscv".
J = use "std/jsondoc".

here = "test/firmware".
qosRev = "ab517015af763788ea11533a744ae7fe01880346".

abiOf bits = if bits == 32 then "ilp32" else "lp64".
ops text operands = List.map (fn op -> (op, operands)) (String.words text).

# Check emitted opcodes against binutils, including all shift boundaries.
instructionMatrix ph bits =
  abi = abiOf bits;
  out = "build/matrix{bits}";
  _ = R.tool ["mkdir", "-p", out];
  body = [("lui", "t0 <- 0xabcde"), ("addi", "t1 <- zero, -9")]
    + ops "add sub xor or and sll srl sra slt sltu" "t2 <- t0, t1"
    + ops "andi ori xori slti sltiu" "t2 <- t0, -2048"
    + ops "slli srli srai" "t2 <- t0, {bits - 1}"
    + (if bits == 64 then ops "addw subw sllw srlw sraw" "t2 <- t0, t1" + ops "addiw slliw srliw sraiw" "t2 <- t0, 31" else [])
    + ops "beq bne blt bge bltu bgeu" "t0, t1, .end";
  source = ["section text", "matrix : none -> none", "matrix ="]
    + List.map (fn entry -> case entry of (op, operands) -> "{op} {operands}") body + [".end:", "pseudo ret"];
  wanted = List.map (fn entry -> case entry of (op, _) -> op) body + ["jalr"];
  src = "{out}/matrix.ph";
  _ = writeNow src (String.join "\n" source + "\n");
  _ = R.toolTo "{out}/matrix.s" [ph, "emit", "--abi", abi, src];
  _ = R.tool ["{R.gnu}as", "-march=rv{bits}i", "-mabi={abi}", "-mno-relax", "{out}/matrix.s", "-o", "{out}/matrix.o"];
  dump = R.tool ["{R.gnu}objdump", "-d", "-M", "no-aliases", "{out}/matrix.o"];
  actual = R.captures "^[[:space:]]*[a-f0-9]+:[[:space:]]+[a-f0-9]\{8}[[:space:]]+([[:alnum:]_]+)" dump;
  _ = R.need (actual == wanted) "the disassembly reads {String.join " " actual}, wanted {String.join " " wanted}";
  print "RV{bits}I: {List.len actual} arithmetic, branch and return opcodes matched disassembly".

# The bytes of one section of an object or image, as hex digits.
section path name =
  target = "{path}{name}.bin";
  _ = R.tool ["{R.gnu}objcopy", "-O", "binary", "-j", name, path, target];
  R.hexOf target.

# Repeated expansions must assemble with private labels and HI/LO pairs.
macroMatrix ph bits =
  abi = abiOf bits;
  out = "build/matrix{bits}";
  src = "{out}/macros.ph";
  _ = writeNow src "section rodata
byte : u8
byte = 1
spin : macro Reg
spin 'r =
  pseudo lla 'r <- &byte
  1:
    beq zero, zero, 2f
    jal zero, 1b
  2:
twice : macro Reg
twice 'r =
  spin 'r
  spin 'r
section text
make_probe : macro Ident
make_probe 'symbol =
  export 'symbol : entry () -> ()
  'symbol:
  twice t0
  pseudo ret
make_probe probe
";
  data = R.tool [ph, "emit", "--abi", abi, src];
  _ = R.need (data == R.tool [ph, "emit", "--abi", abi, src]) "two runs emit the same assembly";
  _ = writeNow "{out}/macros.s" data;
  _ = R.tool ["{R.gnu}as", "-march=rv{bits}i", "-mabi={abi}", "-mno-relax", "{out}/macros.s", "-o", "{out}/macros.o"];
  _ = R.need (String.len (section "{out}/macros.o" ".text") == 72) ".text of the macro object is 36 bytes";
  _ = R.tool ["{R.gnu}ld", "-m", "elf{bits}lriscv", "--no-relax", "-e", "probe", "-Ttext=0x10000", "{out}/macros.o", "-o", "{out}/macros.elf"];
  print "RV{bits}I: deterministic nested labels and paired relocations linked".

# Build an example with a boot object, link it for QEMU's virt machine, run it and require
# the exact serial output. Answers the linked image's disassembly.
linkAndRun ph example boot arch wanted objects =
  bits = String.slice arch 2 4;
  abi = if bits == "32" then "ilp32" else "lp64";
  out = "build/{example}";
  _ = R.tool ["mkdir", "-p", out];
  src = "examples/{example}.ph";
  _ = R.toolTo "{out}/checked.s" [ph, "emit", "--abi", abi, src];
  _ = R.toolTo "{out}/checked.lst" [ph, "listing", "--abi", abi, src];
  _ = R.tool ["{R.gnu}as", "-march={arch}", "-mabi={abi}", "-mno-relax", boot, "-o", "{out}/boot.o"];
  _ = R.tool ["{R.gnu}as", "-march={arch}", "-mabi={abi}", "-mno-relax", "{out}/checked.s", "-o", "{out}/checked.o"];
  elf = "{out}/virt.elf";
  _ = R.tool (["{R.gnu}ld", "-m", "elf{bits}lriscv", "--no-relax", "-T", "{here}/virt.ld", "{out}/boot.o", "{out}/checked.o"] + objects + ["-o", elf]);
  dump = R.tool ["{R.gnu}objdump", "-d", "-M", "no-aliases", elf];
  _ = writeNow "{out}/linked.txt" dump;
  _ = R.need (String.contains "elf{bits}-littleriscv" dump) "{elf} is an elf{bits} image";
  actual = R.serial bits elf;
  _ = R.need (actual == wanted) "{elf} printed '{actual}', wanted '{wanted}'";
  dump.

sameSections what a b = List.map (fn name -> (
  original = section a name;
  R.need (original != "" and original == section b name) "{what}: {name} matches and is not empty")) [".text", ".rodata"].

# Keep the handwritten callbacks as an independent expansion oracle.
compareUart ph =
  out = "build/qos-virt";
  _ = R.tool ["mkdir", "-p", out];
  _ = List.map (fn entry -> case entry of (tag, src) -> (
      _ = R.toolTo "{out}/{tag}.s" [ph, "emit", "--abi", "lp64", src];
      R.tool ["{R.gnu}as", "-march=rv64i", "-mabi=lp64", "-mno-relax", "{out}/{tag}.s", "-o", "{out}/{tag}.o"]))
    [("original", "{here}/qos-virt-original.ph"), ("macros", "examples/qos-virt.ph")];
  _ = sameSections "UART object" "{out}/original.o" "{out}/macros.o";
  print "UART object .text and .rodata match the handwritten fixture".

# a number as JSON text holds it: decimal, or hex after 0x
number text =
  hex = String.startsWith "0x" text;
  digits = if hex then String.slice text 2 (String.len text) else text;
  valid = digits != "" and List.all (fn i -> (c = String.at digits i; (c >= 48 and c <= 57) or (hex and ((c >= 97 and c <= 102) or (c >= 65 and c <= 70))))) (List.range 0 (String.len digits - 1));
  if not valid then error "not a number: {text}"
  else if hex then R.hexValue digits
  else List.fold (fn n i -> n * 10 + String.at digits i - 48) 0 (List.range 0 (String.len digits - 1)).
textAt keys doc = case J.path keys doc of Ok v -> (case J.text v of Ok t -> t | Err _ -> "") | Err _ -> "".

qosConsole ph qos =
  revision = String.trim (R.tool ["git", "-C", qos, "rev-parse", "HEAD"]);
  _ = if revision != qosRev then error "expected QOS {qosRev}, found {revision}" else Unit;
  paths = ["bsp/virt/board.json", "hal/drivers/uart16550.c", "hal/drivers/uart16550.h", "hal/classes/console.h"];
  _ = R.tool (["git", "-C", qos, "diff", "--exit-code", "HEAD", "--"] + paths);
  devices = case J.get "devices" (unwrap (J.parse (readPath "{qos}/bsp/virt/board.json"))) of Ok (J.JArr items) -> items | _ -> error "board.json has no devices list";
  uart = case List.filter (fn d -> textAt ["name"] d == "con0" and textAt ["driver"] d == "uart16550") devices of
      [one] -> one
    | found -> error "check failed: one con0 uart16550 device, found {List.len found}";
  base = number (textAt ["params", "base"] uart);
  _ = R.need (base == number (textAt ["base"] uart) and base == 268435456) "the console's base is 0x10000000 in both places";
  out = "build/qos-virt";
  _ = R.tool ["mkdir", "-p", out];
  compile = (fn src obj -> R.tool ["{R.gnu}gcc", "-std=c11", "-ffreestanding", "-O2", "-march=rv64i", "-mabi=lp64",
    "-mno-relax", "-mcmodel=medany", "-msmall-data-limit=0", "-I", qos, "-DCON0=0x{R.toHex base}", "-c", src, "-o", obj]);
  objs = ["{out}/uart16550.o", "{out}/qos.o"];
  _ = compile "{qos}/hal/drivers/uart16550.c" "{out}/uart16550.o";
  _ = compile "{here}/qos.c" "{out}/qos.o";
  dump = linkAndRun ph "qos-virt" "{here}/qos.s" "rv64i" "Phantasm -> QOS\n" objs;
  # Compare after relocation too. Identical unlinked bytes alone would
  # miss a reference to the wrong symbol.
  _ = R.tool (["{R.gnu}ld", "-m", "elf64lriscv", "--no-relax", "-T", "{here}/virt.ld", "{out}/boot.o", "{out}/original.o"] + objs + ["-o", "{out}/original.elf"]);
  _ = sameSections "UART linked" "{out}/original.elf" "{out}/virt.elf";
  _ = print "UART linked .text and .rodata match the handwritten fixture";
  _ = List.map (fn func -> R.need (String.contains "<{func}>:" dump) "the image holds {func}") ["uart_read", "uart_write", "greet", "u_open", "u_write", "console_write"];
  print "QOS {String.slice revision 0 12} virt: driver and Phantasm callbacks, exact 16-byte UART output".

check ph qos =
  _ = R.versions Unit;
  _ = List.map (fn bits -> (_ = instructionMatrix ph bits; macroMatrix ph bits)) [32, 64];
  hello = linkAndRun ph "hello32" "test/rv64/boot.s" "rv32i" R.expected [];
  _ = R.need (R.found "sw[[:space:]]+ra,4\\(sp\\)" hello) "hello32 saves ra at 4(sp)";
  _ = print "RV32I: ILP32 call, stack and exact hello output";
  traps = linkAndRun ph "virt-trap" "{here}/traps.s" "rv64i_zicsr" "!" [];
  _ = R.need (String.contains "mret" traps and String.contains "csrrci" traps and String.contains "csrrs" traps) "the trap image uses mret, csrrci and csrrs";
  _ = print "RV64I: ECALL, hart 0 software IRQ, register and MIE restoration, padded struct counters";
  _ = compareUart ph;
  if qos != "" then qosConsole ph qos else Unit.

>! case args Unit of
    [ph] -> check ph ""
  | [ph, qos] -> check ph qos
  | _ -> (_ = IO.stderrText "usage: sol test/firmware.sol PHANTASM [QOS_CHECKOUT]\n"; Script.exit 1).
