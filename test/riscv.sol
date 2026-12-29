# Intent: what the RISC-V test drivers share (rv64.sol, firmware.sol, interop.sol): running a
# tool with a time limit, the pinned tool versions, assembling, running an image under QEMU,
# and searching a disassembly. It replaces the helpers the Python drivers took from rv64.py.
#
# Sol has no regular expressions, so a pattern is given to `grep -E` or `sed -E`: POSIX
# classes stand in for Python's (`[[:space:]]` for `\s`), and `edge` for a `\b` that ends a word.

gnu = "riscv64-unknown-elf-".
expected = "hello, world!".

# A tool's standard output. A status other than 0, or 15 seconds without an end, stops the run.
toolIn dir env argv =
  case Proc.runNow (ProcessSpec argv dir env "" 15000) of
    Ok (ProcessResult code out err) -> (if code == 0 then out else error "{String.join " " argv}: exit {code}\n{err}")
  | Err why -> error why.
tool argv = toolIn "" [] argv.
# The same, with standard output written to a file as the bytes they are.
toolTo path argv = _ = tool (["sh", "-c", "out=$1; shift; exec \"$@\" > \"$out\"", "sh", path] + argv); Unit.
status argv input = case Proc.runNow (ProcessSpec argv "" [] input 15000) of Ok (ProcessResult code _ _) -> code | Err why -> error why.

need ok what = if ok then Unit else error "check failed: {what}".
firstLine text = case String.lines text of line :: _ -> line | [] -> "".

versions u =
  _ = List.map (fn name -> (
      line = firstLine (tool ["{gnu}{name}", "--version"]);
      if String.endsWith " 2.43.1" line then Unit else error "expected binutils 2.43.1, found {line}")) ["as", "ld", "objdump", "objcopy", "nm"];
  if String.startsWith "QEMU emulator version 11.2.0" (tool ["qemu-system-riscv64", "--version"]) then Unit else error "expected QEMU 11.2.0".

assembleFor arch source target = _ = tool ["{gnu}as", "-march={arch}", "-mabi=lp64", "-mno-relax", source, "-o", target]; Unit.
assemble source target = assembleFor "rv64i" source target.

# What an image prints on the serial port of QEMU's `virt` machine with `bits` of 32 or 64.
serial bits elf = tool ["qemu-system-riscv{bits}", "-machine", "virt", "-m", "32M", "-bios", "none",
  "-display", "none", "-serial", "stdio", "-monitor", "none", "-kernel", elf].
execute elf wanted = (actual = serial "64" elf; need (actual == wanted) "{elf} printed '{actual}', wanted '{wanted}'").

# The bytes of a file as hex digits, for an exact comparison.
hexOf path = Hex.encode (unwrap (readBytes path)).

# `edge` ends a word where Python had `\b` after it.
edge = "([^[:alnum:]_]|$)".
found pattern text = status ["grep", "-Eq", "--", pattern] text == 0.
countOf pattern text = String.trim (toolLines ["grep", "-Ec", "--", pattern] text).
# standard output of a filter over `text`, whatever its status (grep answers 1 for no match)
toolLines argv text = case Proc.runNow (ProcessSpec argv "" [] text 15000) of Ok (ProcessResult _ out _) -> out | Err why -> error why.
# each match's first group, one per line of `text` that matches, in order
captures pattern text = List.filter (fn l -> l != "") (String.lines (toolLines ["sed", "-nE", "s/{pattern}.*/\\1/p"] text)).

hexDigit n = String.slice "0123456789abcdef" n (n + 1).
# lower-case hex of a number below 2^36, without leading zeros
toHex n = (digits = List.map (fn k -> (n / (16 ^ k)) % 16) [8, 7, 6, 5, 4, 3, 2, 1, 0];
  case List.fold (fn out d -> if out == "" and d == 0 then "" else out + hexDigit d) "" digits of "" -> "0" | text -> text).
hexValue text = List.fold (fn n i -> (c = String.at text i; n * 16 + (if c >= 97 then c - 87 else if c >= 65 then c - 55 else c - 48))) 0 (List.range 0 (String.len text - 1)).
