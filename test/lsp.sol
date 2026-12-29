# Intent: exercise the JavaScript language server over stdio, with real CLI checks. It
# replaces test/lsp.py. It catches wrong hovers, definitions, symbols, completions and
# diagnostics (also inside macro expansions), stale answers after an edit, ranges that are not
# counted in UTF-16 units, a missing compiler that is not reported, and checker runs that
# are not coalesced or cancelled when edits arrive quickly.
#
# Run it from the repository root, with the path of a built phantasm, after `npm ci` in
# editors/vscode:
#   sol test/lsp.sol "$(cabal list-bin exe:phantasm)"
#
# The server is a child process on pipes. Its handle is linear, so it is threaded through
# every step as `s`, with the call counter beside it, and a failed check kills the server
# before it stops the run. Reading a reply's body is a loop over that handle, which the
# checker accepts only as `unsafe`.
unsafe program.
J = use "std/jsondoc".
L = use "std/list".

uri = "file:///tmp/幽霊.ph".
server = "editors/vscode/server.js".
# no answer in this long ends the run (the Python driver killed the server after 20 seconds)
patience = 20000.

fail c msg = _ = Child.kill c; error msg.
ensure ok what s = case s of (c, n) -> if ok then (c, n) else fail c "check failed: {what}".

# --- reading JSON answers ---
at keys j = case J.path keys j of Ok v -> v | Err _ -> J.JNull.
textOf j = case j of J.JStr t -> t | _ -> "".
intOf j = case j of J.JNum n -> n | _ -> (-1).
items j = case j of J.JArr xs -> xs | _ -> [].
isNull j = case j of J.JNull -> True | _ -> False.
present j = case j of J.JNull -> False | J.JBool b -> b | J.JArr xs -> xs != [] | _ -> True.
labels key j = List.map (fn x -> textOf (at [key] x)) (items j).
within small big = List.all (fn x -> List.any (fn y -> y == x) big) small.
sameSet a b = within a b and within b a.
hoverText j = textOf (at ["contents", "value"] j).
startLine j = intOf (at ["range", "start", "line"] j).

# --- the editor's side of the wire ---
launch compiler abi = case Child.open ["node", server, "--stdio", "--compiler={compiler}", "--abi={abi}"] of
  Ok c -> (c, 0) | Err why -> error why.

tell method params extra s = case s of (c, n) ->
  body = J.render (J.JObj (List.concat [[("jsonrpc", J.JStr "2.0"), ("method", J.JStr method), ("params", params)], extra]));
  (w, c) = Child.write (unwrap (Utf8.encode "Content-Length: {String.len body}\r\n\r\n{body}")) c;
  case w of Ok _ -> (c, n) | Err why -> fail c why.

body : unsafe Int -> Int -> Bytes -> Child -> (Bytes, Child) .
body deadline need got c = if need <= 0 then (got, c) else (
  remaining = deadline - Sys.uptimeMs Unit;
  if remaining <= 0 then fail c "reply body timed out" else (
    (r, c) = Child.read need remaining c;
    case r of
        Ok b -> (if Bytes.len b == 0 then fail c "reply body timed out"
                 else body deadline (need - Bytes.len b) (Bytes.concat [got, b]) c)
      | Err why -> fail c why)).

decimal text = List.fold (fn n i -> n * 10 + String.at text i - 48) 0 (List.range 0 (String.len text - 1)).

nextMessage s = case s of (c, n) ->
  deadline = Sys.uptimeMs Unit + patience;
  (h, c) = Child.expect "\r\n\r\n" patience c;
  header = case h of Ok b -> Utf8.decodeReplace b | Err why -> "(no header: {why})";
  if not (String.startsWith "Content-Length:" header) then fail c "check failed: a Content-Length header, got '{header}'"
  else (
    (b, c) = body deadline (decimal (String.trim (String.slice header 15 (String.len header)))) (unwrap (Bytes.fromList [])) c;
    case J.parse (Utf8.decodeReplace b) of Ok reply -> (reply, (c, n)) | Err why -> fail c why).

call method params s = case s of (c, n) ->
  s = tell method params [("id", J.JStr "{n + 1}")] (c, n + 1);
  (reply, s) = nextMessage s;
  s = ensure (textOf (at ["id"] reply) == "{n + 1}" and (case J.get "result" reply of Ok _ -> True | Err _ -> False)) "an answer to {method}: {J.render reply}" s;
  (at ["result"] reply, s).

queryIn doc action line char s = call "textDocument/{action}" (J.JObj [
  ("textDocument", J.JObj [("uri", J.JStr doc)]), ("position", J.JObj [("line", J.JNum line), ("character", J.JNum char)])]) s.
query action line char s = queryIn uri action line char s.

openDoc doc text version s = tell "textDocument/didOpen" (J.JObj [("textDocument", J.JObj [
  ("uri", J.JStr doc), ("version", J.JNum version), ("languageId", J.JStr "phantasm"), ("text", J.JStr text)])]) [] s.
edit text version s = tell "textDocument/didChange" (J.JObj [
  ("textDocument", J.JObj [("uri", J.JStr uri), ("version", J.JNum version)]),
  ("contentChanges", J.JArr [J.JObj [("text", J.JStr text)]])]) [] s.

# The next message must be the diagnostics of `doc` at `version`; -1 stands for no version.
diagnosticsOf doc version s =
  (reply, s) = nextMessage s;
  s = ensure (textOf (at ["method"] reply) == "textDocument/publishDiagnostics") "diagnostics next: {J.render reply}" s;
  seen = case at ["params", "version"] reply of J.JNum v -> v | _ -> (-1);
  s = ensure (textOf (at ["params", "uri"] reply) == doc and seen == version) "diagnostics for {doc} at version {version}: {J.render reply}" s;
  (items (at ["params", "diagnostics"] reply), s).
diagnostics version s = diagnosticsOf uri version s.

start s =
  (result, s) = call "initialize" (J.JObj [("processId", J.JNull), ("rootUri", J.JNull), ("capabilities", J.JObj [])]) s;
  caps = at ["capabilities"] result;
  s = ensure (intOf (at ["textDocumentSync", "change"] caps) == 1) "full document sync" s;
  s = ensure (present (at ["semanticTokensProvider", "full"] caps)) "full semantic tokens" s;
  tell "initialized" (J.JObj []) [] s.

# A clean end: shutdown, exit, and status 0 within five seconds.
finish s =
  (_, s) = call "shutdown" J.JNull s;
  (c, _) = tell "exit" J.JNull [] s;
  case Child.wait 5000 c of Ok 0 -> Unit | Ok code -> error "check failed: the server exited {code}" | Err why -> error "check failed: {why}".

# --- lines of a source text ---
indexWhere test lines = case List.filter (fn entry -> case entry of (_, line) -> test line) (L.indexed lines) of (i, _) :: _ -> i | [] -> error "no such line".
indexFrom from value lines = from + indexWhere (fn line -> line == value) (List.drop from lines).
lineAt i lines = case List.drop i lines of line :: _ -> line | [] -> "".
has needle = (fn line -> String.contains needle line).

# Every `bne ... .bad` jumps to the next `.bad:` label.
badLabel lines s entry = case entry of (i, line) ->
  if String.contains "bne" line and String.contains ".bad" line then (
    (answer, s) = query "definition" i (String.indexOf "bad" line) s;
    ensure (startLine answer == indexFrom i ".bad:" lines) "line {i}: bne goes to the next .bad label" s)
  else s.

exercise compiler =
  text = readPath "examples/qos-virt.ph";
  lines = String.lines text;
  row = indexWhere (has "Uart.lsr") lines;
  col = String.indexOf "lsr" (lineAt row lines);
  s = start (launch compiler "lp64");
  s = openDoc uri text 1 s;
  (found, s) = diagnostics 1 s;
  s = ensure (found == []) "the example has no diagnostics" s;
  (hover, s) = query "hover" row col s;
  s = ensure (String.contains "offset 5 (read-only)" (hoverText hover)) "hover on lsr: offset 5, read-only" s;
  (answer, s) = query "definition" row col s;
  s = ensure (startLine answer == 2 and intOf (at ["range", "start", "character"] answer) == String.indexOf "lsr" (lineAt 2 lines)) "lsr is defined on line 2" s;
  (symbols, s) = query "documentSymbol" 0 0 s;
  s = ensure (within ["Uart.lsr", "uart_read", "con0", "greet"] (labels "name" symbols)) "the document symbols" s;
  (tokens, s) = query "semanticTokens/full" 0 0 s;
  s = ensure (items (at ["data"] tokens) != []) "semantic tokens" s;
  s = List.fold (badLabel lines) s (L.indexed lines);
  (first, s) = query "hover" 0 12 s;
  (second, s) = query "hover" 7 14 s;
  s = ensure (isNull first and isNull second) "no hover on a keyword or a comment" s;
  s = edit (String.replace "Uart.lsr" "Uart.ier" text) 2 s;
  (found, s) = diagnostics 2 s;
  s = ensure (List.len found == 1 and List.all (fn err -> String.contains "write-only" (textOf (at ["message"] err)) and startLine err == row) found) "one write-only error on the read" s;
  s = edit (String.replace "Uart.lsr" "Uart." text) 3 s;
  (found, s) = diagnostics 3 s;
  s = ensure (found != []) "an unfinished field is an error" s;
  (offered, s) = query "completion" row col s;
  s = ensure (sameSet (labels "label" offered) ["lsr", "ier", "lcr", "data"]) "the fields offered after Uart." s;
  s = edit (String.replace "lsr: u8 @5" "lsr: u8 @7" text) 4 s;
  s = edit text 3 s;
  (found, s) = diagnostics 4 s;
  s = ensure (found == []) "an older version does not replace version 4" s;
  (hover, s) = query "hover" row col s;
  s = ensure (String.contains "offset 7" (hoverText hover)) "hover follows the newest text" s;
  call = indexWhere (has "uart_store sb lcr") lines;
  (hover, s) = query "hover" call 3 s;
  preview = hoverText hover;
  s = ensure (String.contains "inclusive-bytes=12" preview and String.contains "exclusive-bytes=12" preview) "the expansion's sizes" s;
  s = ensure (String.contains "memory=MMIO:sb:write1" preview and String.contains "sb a1, 3(t0)" preview) "the expansion's store" s;
  s = ensure (not (String.contains "sb a1, 0(t0)" preview)) "no store to the wrong field" s;
  (answer, s) = query "definition" call 3 s;
  s = ensure (startLine answer == indexFrom 0 "uart_store : macro Store Ident Reg Reg" lines) "the macro's definition" s;
  (offered, s) = query "completion" call (String.indexOf "sb" (lineAt call lines)) s;
  s = ensure (sameSet (labels "label" offered) ["sb", "sh", "sw", "sd"]) "the stores offered for a Store argument" s;
  # Report both the expansion and the template location.
  s = edit (String.replace "uart_store sb lcr" "uart_store sb lsr" text) 5 s;
  (found, s) = diagnostics 5 s;
  s = (case found of
      [err, template] -> (
        s = ensure (startLine template == indexWhere (has "mmio 'op") lines and String.contains "read-only" (textOf (at ["message"] template))) "the template's line is reported" s;
        s = ensure (String.contains "read-only" (textOf (at ["message"] err)) and String.contains "in uart_store" (textOf (at ["message"] err))) "the expansion names its macro" s;
        ensure (startLine err == call) "the expansion's line is reported" s)
    | _ -> ensure False "two diagnostics for a bad expansion, got {List.len found}" s);
  # The outer invocation, nested invocation and instruction must all
  # point to the same rejected expansion. No stale successful preview.
  nested = String.join "\n" ["inner : macro Reg", "inner 'r =", "  addi 'r <- t5, 1",
                             "outer : macro Reg", "outer 'r =", "  inner 'r",
                             "section text", "f : entry () -> ()", "f:", "  outer t1", "  pseudo ret"];
  s = edit nested 6 s;
  (found, s) = diagnostics 6 s;
  s = ensure (List.map startLine found == [9, 5, 2]) "a nested expansion is reported at lines 9, 5 and 2" s;
  (hover, s) = query "hover" 9 3 s;
  s = ensure (not (String.contains "inclusive-bytes" (hoverText hover))) "no preview of a rejected expansion" s;
  s = edit (String.replace "t5" "zero" nested) 7 s;
  (found, s) = diagnostics 7 s;
  s = ensure (found == []) "the repaired macro is clean" s;
  (hover, s) = query "hover" 9 3 s;
  s = ensure (String.contains "exclusive-bytes=0" (hoverText hover)) "the outer call's own size is 0" s;
  (hover, s) = query "hover" 5 3 s;
  s = ensure (String.contains "addi t1, zero, 1" (hoverText hover)) "the inner call's expansion" s;
  other = "untitled:another.ph";
  s = openDoc other "section text\nf : none -> none\nf =\n\tpseudo call greet\n\tpseudo ret\n" 1 s;
  (found, s) = diagnosticsOf other 1 s;
  s = ensure (List.len found == 1 and List.all (fn err -> String.contains "unknown routine" (textOf (at ["message"] err)) and intOf (at ["range", "start", "character"] err) == 1) found) "a second document has its own scope" s;
  (answer, s) = queryIn other "definition" 3 13 s;
  s = ensure (isNull answer) "no definition across documents" s;
  s = tell "textDocument/didClose" (J.JObj [("textDocument", J.JObj [("uri", J.JStr uri)])]) [] s;
  (found, s) = diagnostics (-1) s;
  s = ensure (found == []) "closing clears the diagnostics" s;
  (hover, s) = query "hover" row col s;
  s = ensure (isNull hover) "no hover in a closed document" s;
  s = tell "unknown/request" (J.JObj []) [("id", J.JNum 999)] s;
  (reply, s) = nextMessage s;
  s = ensure (intOf (at ["error", "code"] reply) == (-32601)) "an unknown request is refused with -32601" s;
  _ = finish s;
  print "LP64: checks, navigation, highlighting, scopes, versions, close and shutdown passed".

profile compiler entry = case entry of (abi, sample) ->
  s = start (launch compiler abi);
  s = openDoc uri (readPath sample) 1 s;
  (found, s) = diagnostics 1 s;
  s = ensure (found == []) "{sample} is clean under {abi}" s;
  (offered, s) = query "completion" 0 0 s;
  s = ensure (List.any (fn l -> l == "ld") (labels "label" offered) == (abi != "ilp32" and abi != "fpr-raw-rv32-v1")) "ld is offered only on 64-bit profiles" s;
  s = edit "section text\nf : none -> none\nf =\n\t💡\n" 2 s;
  (found, s) = diagnostics 2 s;
  place = (fn err end -> (intOf (at ["range", end, "line"] err), intOf (at ["range", end, "character"] err)));
  s = ensure (List.len found == 1 and List.all (fn err -> place err "start" == (3, 1) and place err "end" == (3, 3)) found) "an emoji is two UTF-16 units wide" s;
  _ = finish s;
  print "{abi} profile and UTF-16 ranges passed".

# The log as it is now. (`readPath` would answer the same text each time within one statement:
# a statement's reads are a snapshot.)
logLines log = case Proc.runNow (ProcessSpec ["cat", log] "" [] "" 5000) of Ok (ProcessResult 0 out _) -> String.lines out | _ -> [].

# A compiler that does not exist, then one that is slow on purpose.
scheduling u =
  text = "section text\nf : none -> none\nf =\n  pseudo ret\n";
  tmp = tempDir "phantasm-lsp";
  exe = "{tmp}/delayed checker";
  s = start (launch exe "lp64");
  s = openDoc uri text 1 s;
  (found, s) = diagnostics 1 s;
  s = ensure (List.len found == 1 and List.all (fn warning -> intOf (at ["severity"] warning) == 2 and String.contains "compilerPath" (textOf (at ["message"] warning))) found) "a missing compiler is one warning" s;
  (answer, s) = query "definition" 2 0 s;
  s = ensure (startLine answer == 1) "local analysis works without the compiler" s;
  (tokens, s) = query "semanticTokens/full" 0 0 s;
  s = ensure (items (at ["data"] tokens) != []) "semantic tokens without the compiler" s;
  _ = finish s;

  # The stand-in records the last line of each source it is given, and takes three
  # seconds to fail on one that says `slow`. Its `sleep` is kept off the pipes: when the
  # server kills the stand-in, a sleep still holding them would keep that run open.
  _ = writeNow exe "#!/bin/sh
src=$(cat)
printf '%s\\n' \"$src\" | tail -n 1 >> \"$0.calls\"
case $src in *slow*) sleep 3 < /dev/null > /dev/null 2>&1; echo 'stale error' >&2; exit 1 ;; esac
";
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["chmod", "700", exe] "" [] "" 0));
  log = "{exe}.calls";
  s = start (launch exe "lp64");
  s = openDoc uri "{text}# skip" 1 s;
  s = edit "{text}# slow" 2 s;
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["sh", "-c", "i=0; while [ $i -lt 100 ]; do [ -s \"$1\" ] && exit 0; sleep 0.02; i=$((i+1)); done", "sh", log] "" [] "" 0));
  s = ensure (logLines log == ["# slow"]) "the first edit is skipped: only the slow one is checked" s;
  (hover, s) = query "hover" 2 0 s;
  s = ensure (String.startsWith "f :" (hoverText hover)) "hover answers while the checker runs" s;
  s = edit "{text}# latest" 3 s;
  (found, s) = diagnostics 3 s;
  s = ensure (found == []) "the slow run's error is dropped" s;
  (_, s) = query "completion" 3 2 s;
  (_, s) = query "semanticTokens/full" 0 0 s;
  s = edit "{text}f : none -> none" 4 s;
  (found, s) = diagnostics 4 s;
  s = ensure (List.len found == 1 and List.all (fn err -> String.contains "Duplicate" (textOf (at ["message"] err))) found) "a duplicate is found without the compiler" s;
  _ = Sys.sleepUs 300000;
  s = ensure (logLines log == ["# slow", "# latest"]) "the checker ran twice: the slow text and the latest" s;
  _ = finish s;
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["rm", "-rf", tmp] "" [] "" 0));
  print "Missing CLI, local analysis, edit coalescing and cancellation passed".

>! case args Unit of
    [given] -> (
      ProcessResult code cli _ = unwrap (Proc.runNow (ProcessSpec ["sh", "-c", "test -e \"$1\" && cd \"$(dirname \"$1\")\" && printf '%s/%s' \"$(pwd -P)\" \"$(basename \"$1\")\"", "sh", given] "" [] "" 0));
      _ = if code != 0 then error "no such file: {given}" else Unit;
      _ = exercise cli;
      _ = List.map (profile cli) [("ilp32", "examples/hello32.ph"), ("fpr-raw-321", "test/interop/bridge.ph"),
        ("fpr-raw-rv32-v1", "test/word-v1/bridge32.ph"), ("fpr-raw-rv64-v1", "test/word-v1/bridge64.ph")];
      scheduling Unit)
  | _ -> (_ = IO.stderrText "usage: sol test/lsp.sol PHANTASM\n"; Script.exit 1).
