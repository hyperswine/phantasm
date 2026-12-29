# Intent: run the desktop client in an isolated VS Code extension development host. It
# replaces test/vscode.py. It catches a client that fails to start the server or to show
# semantic highlighting, field hover, definition, completion, a live error and its repair
# (the checks are in editors/vscode/test.js), from the source folder or from a packed VSIX.
#
# Run it from the repository root. It opens a VS Code window for a few seconds:
#   sol test/vscode.sol "$(cabal list-bin exe:phantasm)" [VSIX]
#
# VS Code gets its own user-data and extensions folders in a scratch folder, so the user's
# settings and extensions are neither used nor changed.
J = use "std/jsondoc".

complain text = _ = IO.stderrText text; Unit.
stop text = _ = complain "{text}\n"; Script.exit 1.

# The absolute path of an existing file or folder, or "" when there is none.
resolved path = case Proc.runNow (ProcessSpec ["sh", "-c", "test -e \"$1\" && cd \"$(dirname \"$1\")\" && printf '%s/%s' \"$(pwd -P)\" \"$(basename \"$1\")\"", "sh", path] "" [] "" 0) of
  Ok (ProcessResult 0 out _) -> out | _ -> "".

succeeded limit argv = case Proc.runNow (ProcessSpec argv "" [] "" limit) of
  Ok (ProcessResult 0 _ _) -> True | _ -> False.

settings compiler = J.render (J.JObj [
  ("phantasm.compilerPath", J.JStr compiler),
  ("editor.semanticHighlighting.enabled", J.JBool True),
  ("telemetry.telemetryLevel", J.JStr "off"),
  ("update.mode", J.JStr "none"),
  ("files.hotExit", J.JStr "off")]).

hostPackage = J.render (J.JObj [
  ("name", J.JStr "phantasm-test-host"), ("publisher", J.JStr "local"), ("version", J.JStr "0.0.1"),
  ("engines", J.JObj [("vscode", J.JStr "^1.82.0")])]).

# The last lines of each renderer log, for a run that did not pass.
logTails base = case Proc.runNow (ProcessSpec ["sh", "-c", "for f in \"$1\"/user/logs/*/window*/renderer.log; do [ -f \"$f\" ] && tail -n 6 \"$f\"; done; true", "sh", base] "" [] "" 0) of
  Ok (ProcessResult _ out _) -> out | _ -> "".

check compiler vsix =
  client = resolved "editors/vscode";
  base = tempDir "phantasm-client";
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["mkdir", "-p", "{base}/user/User", "{base}/test-host"] "" [] "" 0));
  _ = writeNow "{base}/user/User/settings.json" (settings compiler);
  result = "{base}/result";
  code = ["code", "--user-data-dir", "{base}/user", "--extensions-dir", "{base}/extensions"];
  packed = vsix != "";
  # Start an otherwise empty development host so the installed package handles .ph files.
  _ = if packed then writeNow "{base}/test-host/package.json" hostPackage else Unit;
  installed = not packed or succeeded 60000 (List.concat [code, ["--install-extension", vsix]]);
  development = if packed then "{base}/test-host" else client;
  ran = installed and succeeded 75000 (List.concat [["env", "PHANTASM_TEST_RESULT={result}"], code,
    if packed then [] else ["--disable-extensions"],
    ["--new-window", "--wait", "--extensionDevelopmentPath={development}", "--extensionTestsPath={client}/test.js"]]);
  # Some CLI versions return success even for failed extension tests.
  verdict = case Proc.runNow (ProcessSpec ["cat", result] "" [] "" 0) of Ok (ProcessResult 0 out _) -> String.trim out | _ -> "";
  passed = ran and verdict == "passed";
  _ = if passed then Unit else complain (logTails base);
  ProcessResult _ _ _ = unwrap (Proc.runNow (ProcessSpec ["rm", "-rf", base] "" [] "" 0));
  if not installed then stop "VS Code could not install {vsix}"
  else if not passed then stop "The Phantasm client did not finish all checks"
  else print "VS Code client passed semantic highlighting, field hover, definition, completion, live error and repair".

start given vsixGiven =
  compiler = resolved given;
  vsix = if vsixGiven == "" then "" else resolved vsixGiven;
  if compiler == "" then stop "no such file: {given}"
  else if vsixGiven != "" and vsix == "" then stop "no such file: {vsixGiven}"
  else if resolved "editors/vscode/test.js" == "" then stop "run this from the repository root"
  else check compiler vsix.

>! case args Unit of
    [given] -> start given ""
  | [given, vsix] -> start given vsix
  | _ -> stop "usage: sol test/vscode.sol PHANTASM [VSIX]".
