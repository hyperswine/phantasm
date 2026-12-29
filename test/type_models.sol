# Intent: check the finite Sol models, then compare the memory rules with Phantasm. It
# replaces test/type_models.py. It catches a model whose properties stop holding, and a
# checker that accepts or refuses an access, a join of two facts, or an entry and return
# plan differently from the model.
#
# Run it from the repository root, with the path of a built phantasm:
#   sol test/type_models.sol "$(cabal list-bin exe:phantasm)"
# FPR names the `fpr` that runs the models (default `fpr`). A failure stops the run with
# the reason and leaves its scratch folder in the system's temporary folder.
L = use "std/list".

models = "models".

fpr u = case unwrap (Env.get "FPR") of EnvText v -> (if v == "" then "fpr" else v) | EnvMissing -> "fpr".

# One `fpr srs` action on a model: its output, or the end of the run when the status is not `status`.
srs action path extra status =
  ProcessResult code out err = unwrap (Proc.runNow (ProcessSpec ([fpr Unit, "srs", action, path] + extra) "" [] "" 0));
  if code != status then error "{path}: exit {code}\n{out}{err}" else String.trim out.

verifyWith name size properties engine =
  output = srs "check" "{models}/{name}" ["--engine", engine, "--timeout-ms", "60000"] 0;
  expected = ["{size} states, {size - 1} edges"] + List.map (fn prop -> "VERIFIED {prop}") (String.words properties);
  if String.lines output != expected then error "Unexpected {engine} result for {name}\n{output}"
  else print "{name}\n{engine}\n{output}".
verify name size properties = _ = verifyWith name size properties "vm"; verifyWith name size properties "ref".

probe region permission width space op result =
  io = region == "io";
  header = if io then "registers Port = \{ data: {width} @0 {permission} }\ndevice port : Port = 0x10000000\n" else "";
  ptr = if region == "mut" then "*mut " else "*";
  argTypes = if io then "u32" else "{ptr}{width}, u32";
  setup = if io then "  pseudo mmio t0 <- &port\n" else "";
  address = if io then "Port.data[t0]" else "0[a0]";
  src = if io then "a0" else "a1";
  marker = if space == "mmio" then "mmio " else "";
  operands = if String.startsWith "l" op then "a0 <- {address}" else "{address} <- {src}";
  "{header}section text\nprobe : {argTypes} -> {result}\nprobe =\n{setup}  {marker}{op} {operands}\n  pseudo ret\n".

# Phantasm's verdict on a program given on standard input. `fragment` is "" for none.
compare phantasm program abi accepted fragment =
  ProcessResult code out err = unwrap (Proc.runNow (ProcessSpec [phantasm, "check", "--abi", abi, "-"] "" [] program 0));
  _ = if code != (if accepted then 0 else 1) or (not accepted and not (String.contains "-:" err))
      then error "{abi} expected acceptance={accepted}\n{program}{out}{err}" else Unit;
  if not accepted and fragment != "" and not (String.contains fragment err)
  then error "{abi} expected diagnostic fragment '{fragment}'\n{program}{out}{err}" else Unit.

ops = String.words "lb lbu lh lhu lw lwu ld sb sh sw sd".
# what a `[a b c] batch` answer holds between the brackets, or the end of the run
batchBody output = if String.startsWith "[" output and String.endsWith "] batch" output
  then String.slice output 1 (String.len output - 7) else error output.

# One access of the batch against Phantasm; the counts are (total, accepted, loads).
access phantasm abi region perm width space counts entry = case (counts, entry) of ((total, accepted, loads), (op, verdict)) ->
  result = if verdict == "reject" or verdict == "unchanged" then "none" else verdict;
  _ = compare phantasm (probe region perm width space op result) abi (verdict != "reject") "";
  _ = if result != "none" then compare phantasm (probe region perm width space op (if result == "u8" then "u32" else "u8")) abi False "" else Unit;
  (total + 1, accepted + (if verdict != "reject" then 1 else 0), loads + (if result != "none" then 1 else 0)).

batch phantasm tmp rules counts combo = case combo of ((arch, abi), (region, perm), width, space) ->
  queries = "{tmp}/queries.srs";
  terms = String.join " " (List.map (fn op -> "({arch} ({region} {width} {perm} ptr) {space} {op} access)") ops);
  _ = writeNow queries "{rules}init = begin. begin --> [{terms}] batch. [query]\n";
  results = String.words (batchBody (srs "run" queries [] 0));
  _ = if List.len results != List.len ops then error (String.join " " results) else Unit;
  List.fold (access phantasm abi region perm width space) counts (L.zip ops results).

differential phantasm tmp source =
  regions = [("ro", "rw"), ("mut", "rw"), ("io", "ro"), ("io", "wo"), ("io", "rw")];
  rules = String.slice source 0 (String.indexOf "init =" source);
  combos = List.concat (List.map (fn target -> List.concat (List.map (fn region -> List.concat (List.map (fn width ->
    List.map (fn space -> (target, region, width, space)) ["memory", "mmio"]) (String.words "u8 u16 u32 u64"))) regions))
    [("u32", "ilp32"), ("u64", "lp64")]);
  (total, accepted, loads) = List.fold (batch phantasm tmp rules) (0, 0, 0) combos;
  print "{total} accesses matched ({accepted} accepted), {loads} wrong load types rejected".

joinFacts = [
  "lost", "zero", "u8", "u16", "u32", "u64",
  "(ro u8 ptr)", "(mut u8 ptr)", "(ro u32 ptr)", "(mut u32 ptr)",
  "(io uart ptr)", "(original s0)", "(clobbered callee)"].
unusable fact = fact == "lost" or fact == "(clobbered callee)".
# the type of a value fact, or "" for a fact that is not a typed value
valueType fact =
  if fact == "u8" or fact == "u16" or fact == "u32" or fact == "u64" then fact
  else if fact == "(ro u8 ptr)" then "*u8" else if fact == "(mut u8 ptr)" then "*mut u8"
  else if fact == "(ro u32 ptr)" then "*u32" else if fact == "(mut u32 ptr)" then "*mut u32" else "".

# Split on spaces outside brackets, so `(ro u8 ptr)` stays one term. The state is the
# terms so far, the term being read and the bracket depth.
termStep text state i = case state of (terms, cur, depth) ->
  code = String.at text i;
  ch = String.fromCode code;
  if ch == "(" then (terms, cur + ch, depth + 1)
  else if ch == ")" then (terms, cur + ch, depth - 1)
  else if (code == 32 or code == 9 or code == 10 or code == 13) and depth == 0 then (if cur != "" then (terms + [cur], "", depth) else state)
  else (terms, cur + ch, depth).
parseTerms text = if text == "" then [] else (case List.fold (termStep text) ([], "", 0) (List.range 0 (String.len text - 1)) of
  (terms, cur, _) -> if cur != "" then terms + [cur] else terms).

joinSetup fact reg =
  if fact == "lost" then []
  else if fact == "zero" then ["  addi t1 <- zero, 0"]
  else if valueType fact != "" then ["  addi t1 <- {reg}, 0"]
  else if fact == "(io uart ptr)" then ["  pseudo mmio t1 <- &port"]
  else if fact == "(original s0)" then ["  addi t1 <- s0, 0"]
  else if fact == "(clobbered callee)" then ["  pseudo call callee"]
  else error "unknown join fact: {fact}".

# Join lhs with rhs, then run tail. The checker follows the fall-through
# path first and stops at the first bad use, so a fact that cannot be used
# alone goes on the branch. Otherwise the probe would fail before the join.
joinProbe lhs rhs ret tail =
  arg0 = if valueType lhs != "" then valueType lhs else "u64";
  arg1 = if valueType rhs != "" then valueType rhs else "u64";
  first = if unusable lhs then joinSetup rhs "a1" else joinSetup lhs "a0";
  second = if unusable lhs then joinSetup lhs "a0" else joinSetup rhs "a1";
  String.join "\n" ([
    "registers Port = \{ data: u8 @0 ro }",
    "device port : Port = 0x10000000",
    "section text",
    "extern callee : none -> none",
    "probe : {arg0}, {arg1} -> {ret}",
    "probe =",
    "  addi sp <- sp, -16",
    "  sd 8[sp] <- ra",
    "  beq s1, zero, .second"]
    + first + [
    "  jal zero, .join",
    ".second:"]
    + second + [
    ".join:"]
    + tail + [
    "  ld ra <- 8[sp]",
    "  addi sp <- sp, 16",
    "  pseudo ret"]) + "\n".

compareJoin phantasm program accepted fragment =
  ProcessResult code out err = unwrap (Proc.runNow (ProcessSpec [phantasm, "check", "--abi", "lp64", "-"] "" [] program 0));
  ok = code == (if accepted then 0 else 1) and not (not accepted and fragment != "" and not (String.contains fragment err));
  if ok then Unit else error "lp64 join expected acceptance={accepted} fragment='{fragment}'\n{program}{out}{err}".

joinPair phantasm lhs total entry = case entry of (rhs, verdict) ->
  check = (fn ret tail accepted fragment -> compareJoin phantasm (joinProbe lhs rhs ret tail) accepted fragment);
  ty = valueType verdict;
  _ = if verdict == "lost" then (
        # Two unusable facts are refused on the first path already.
        # Only then may the message name the call instead of the join.
        check "none" ["  addi t2 <- t1, 0"] False (if unusable lhs and rhs == "(clobbered callee)" then "clobbered" else "unavailable"))
      else if verdict == "(clobbered callee)" then check "none" ["  addi t2 <- t1, 0"] False "clobbered"
      else if verdict == "(original s0)" then (
        _ = check "none" ["  addi s0 <- zero, 0", "  addi s0 <- t1, 0"] True "";
        check "none" ["  addi t2 <- t1, 1"] False "opaque")
      else if verdict == "zero" then (
        _ = check "u8" ["  addi a0 <- t1, 0"] True "";
        check "u64" ["  addi a0 <- t1, 0"] True "")
      else if ty != "" then (
        _ = check ty ["  addi a0 <- t1, 0"] True "";
        wrong = if String.startsWith "*" ty and not (String.startsWith "*mut " ty) then "*mut {String.slice ty 1 (String.len ty)}" else (if ty == "u8" then "u64" else "u8");
        # A setup failure must not count as the expected type rejection.
        check wrong ["  addi a0 <- t1, 0"] False (if String.startsWith "*mut " wrong then "Ptr Mutable" else if wrong == "u64" then "UInt U64" else "UInt U8"))
      else if verdict == "(io uart ptr)" then (
        _ = check "u8" ["  mmio lbu a0 <- Port.data[t1]"] True "";
        check "u8" ["  lbu a0 <- Port.data[t1]"] False "explicit mmio")
      else error "unexpected join verdict: {verdict}";
  total + 1.

joinRow phantasm tmp rules total lhs =
  queries = "{tmp}/join_queries.srs";
  terms = String.join " " (List.map (fn rhs -> "({lhs} {rhs} join)") joinFacts);
  _ = writeNow queries "{rules}init = begin. begin --> [{terms}] batch. [query]\n";
  results = parseTerms (batchBody (srs "run" queries [] 0));
  _ = if List.len results != List.len joinFacts then error "Expected {List.len joinFacts} join results, got {String.join " " results}" else Unit;
  List.fold (joinPair phantasm lhs) total (L.zip joinFacts results).

differentialJoins phantasm tmp source =
  rules = String.slice source 0 (String.indexOf "init =" source);
  total = List.fold (joinRow phantasm tmp rules) 0 joinFacts;
  print "{total} join pairs matched".

# Mirror the plans in entries.srs. Only a typed result and complete
# restoration of the caller's state satisfy this particular contract.
entryPlan phantasm plan = case plan of (typed, ra, saved, free, mask) ->
  result = if typed then "(a0 : u64)" else "()";
  lines = ["extension zicsr", "section text", "extern leaf : entry () -> {result}",
           "export probe : entry () -> (a0 : u64)", "probe:",
           "addi sp <- sp, -16", "sd 8[sp] <- ra", "sd 0[sp] <- s0",
           "addi s0 <- zero, 1", "pseudo call leaf"]
    + (if ra then ["ld ra <- 8[sp]"] else [])
    + (if saved then ["ld s0 <- 0[sp]"] else [])
    + (if free then ["addi sp <- sp, 16"] else [])
    + ["pseudo irq_save t2"]
    + (if mask then ["pseudo irq_restore t2"] else []);
  accepted = typed and ra and saved and free and mask;
  # Check the first diagnostic the verifier reports. A setup failure
  # would otherwise look like the expected rejection.
  fragment = if accepted then "" else if not mask then "interrupt state" else if not free then "unbalanced"
    else if not ra then "restore ra" else if not saved then "restore s0" else "clobbered";
  compare phantasm (String.join "\n" (lines + ["pseudo ret", ""])) "lp64" accepted fragment.

both = [False, True].
checkEntries phantasm =
  plans = List.concat (List.map (fn typed -> List.concat (List.map (fn ra -> List.concat (List.map (fn saved -> List.concat (List.map (fn free ->
    List.map (fn mask -> (typed, ra, saved, free, mask)) both) both)) both)) both)) both);
  _ = List.map (entryPlan phantasm) plans;
  print "{List.len plans} entry and return plans matched".

checkAll phantasm =
  _ = verify "entries.srs" 127 "entryTerminates exactReturnContract";
  _ = checkEntries phantasm;
  _ = verify "joins.srs" 2380 "completeTriple noInventedFact predecessorOrder grouping idempotent greatestCommonFact";
  _ = verify "access.srs" 1895 "reachesVerdict permissionsAndSpace widthAndArchitecture loadResultAndStoreEffect legalOperationsAccepted";
  tmp = tempDir "phantasm-models";
  _ = writeNow "{tmp}/facts.srs" (readPath "{models}/facts.srs");
  source = readPath "{models}/access.srs";
  # A model broken on purpose: the check must notice a store through a read-only region.
  _ = writeNow "{tmp}/broken.srs" (String.replace "ro write regionAllows = false." "ro write regionAllows = true." source);
  trace = srs "check" "{tmp}/broken.srs" [] 1;
  _ = if String.contains "VIOLATED permissionsAndSpace" trace then Unit else error trace;
  _ = print "Detected illegal read-only store in mutant";
  _ = differential phantasm tmp source;
  _ = differentialJoins phantasm tmp (readPath "{models}/joins.srs");
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["rm", "-rf", tmp] "" [] "" 0));
  Unit.

>! case args Unit of
    [phantasm] -> checkAll phantasm
  | _ -> (_ = IO.stderrText "Usage: sol test/type_models.sol PATH_TO_PHANTASM\n"; Script.exit 1).
