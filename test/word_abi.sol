# Intent: compile current FP-RISC and Phantasm separately. The contract is
# versioned independently of the code cache revision. Only a linked image
# that returns across both boundaries and writes the success byte passes.
# sol test/word_abi.sol "$(cabal list-bin exe:phantasm)" ../fprisc
R = use "riscv".

# A refusal must come from admission, not from a missing executable.
reject env argv needle =
  case Proc.runNow (ProcessSpec argv "" env "" 15000) of
    Ok (ProcessResult code _ err) -> R.need (code != 0 and String.contains needle err) "expected refusal '{needle}', got '{err}'"
  | Err why -> error why.

fixture ph root bits abi top =
  src = "test/word-v1";
  out = "build/word-v1/rv{bits}";
  profile = "fpr-raw-rv{bits}-v1";
  _ = R.tool ["mkdir","-p",out];
  cache = "{String.trim (R.tool ["pwd","-P"])}/{out}/cache";
  env = [("FPR_HOME",root),("FPR_PATH",root),("FPR_FOREIGN",""),("XDG_CACHE_HOME",cache)];
  flags = ["{root}/fpr","compile","--system=bare-metal","--target=rv{bits}",
           "--profile=builtin","--raw-word-v1","--lib",
           "--export=triple:triple,combine:combine,edge:edge","--foreign={src}/peer{bits}.fpr"];
  _ = R.toolIn "" env (flags + ["{src}/word{bits}.fpr","{out}/word.s"]);
  _ = writeNow "{out}/bad.fpr" "profile builtin.\ntriple : Int -> Int .\ntriple x = x.\n";
  _ = reject env (flags + ["{out}/bad.fpr","{out}/bad.s"]) "raw word v1";
  wrongBits = if bits == "32" then "64" else "32";
  _ = reject env (flags + ["{src}/word{wrongBits}.fpr","{out}/mixed.s"]) "The signature of `combine` says";
  asm = readPath "{out}/word.s";
  _ = R.need (String.contains "call fpr_fn_peer" asm) "foreign call disappeared";
  _ = R.need (String.contains "call fpr_alloc" asm == False) "word library retained an allocator";
  contract = "{out}/word.s.wordabi";
  _ = R.need (R.firstLine (readPath contract) == profile) "wrong word profile";
  _ = R.need (String.trim (readPath "{out}/word.s.abirev") != "") "missing code generation revision";
  bridge = "{src}/bridge{bits}.ph";
  emit = [ph,"emit","--abi",profile,"--contract"];
  _ = R.toolTo "{out}/bridge.s" (emit + [contract,bridge]);
  wrong = "{out}/wrong.wordabi";
  _ = writeNow wrong "{profile}\nexport triple 1\nexport combine 2\nexport edge 8\nimport fpr_fn_peer 1\n";
  _ = R.need (R.status (emit + [wrong,bridge]) "" != 0) "accepted a mismatched import";
  _ = R.need (R.status (emit + ["{out}/word.s.abirev",bridge]) "" != 0) "accepted a cache revision as a contract";
  assemble = ["{R.gnu}as","-march=rv{bits}i","-mabi={abi}","-mno-relax"];
  _ = R.tool (assemble + ["{out}/word.s","-o","{out}/word.o"]);
  _ = R.need (String.trim (R.tool ["{R.gnu}nm","-u","{out}/word.o"]) == "U fpr_fn_peer") "unexpected runtime dependency";
  _ = R.tool (assemble + ["{out}/bridge.s","-o","{out}/bridge.o"]);
  _ = R.tool (assemble + ["--defsym","TOP={top}","{src}/boot.s","-o","{out}/boot.o"]);
  _ = writeNow "{out}/link.ld" "ENTRY(_start)\nSECTIONS \{ .text 0x80000000 : \{ *(.text.boot) *(.text .text.*) } }\n";
  image = "{out}/word.elf";
  _ = R.tool ["{R.gnu}ld","-m","elf{bits}lriscv","--no-relax","--gc-sections","-T","{out}/link.ld",
              "{out}/boot.o","{out}/bridge.o","{out}/word.o","-o",image];
  _ = R.toolTo "{out}/word.txt" ["{R.gnu}objdump","-dr",image];
  _ = R.need (R.serial bits image == "K") "missing success marker";
  print "{profile}: both directions, XLEN, saved registers, eighth argument and negative contracts passed".

check ph given =
  _ = R.versions Unit;
  root = String.trim (R.tool ["sh","-c","cd \"$1\" && pwd -P","sh",given]);
  _ = fixture ph root "32" "ilp32" "31";
  fixture ph root "64" "lp64" "63".

>! case args Unit of
    [ph,root] -> check ph root
  | _ -> (_ = IO.stderrText "usage: sol test/word_abi.sol PHANTASM FPRISC_CHECKOUT\n"; Script.exit 1).
