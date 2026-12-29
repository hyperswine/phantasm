# Phantasm editor support

22 December 2026

The JavaScript [language server](../editors/vscode/server.js) indexes unsaved
source as you type. The Haskell `phantasm` command checks the program after
a short pause. You can use the CLI independently of Node and VS Code.

## Try it in VS Code

From the Phantasm root, build the CLI and install the editor dependencies
with Node.js 22 and npm.

```sh
cabal build exe:phantasm
npm ci --ignore-scripts --prefix editors/vscode
cabal list-bin exe:phantasm
```

Set `phantasm.compilerPath` in VS Code user settings to the absolute path
from the last command, or put this build of `phantasm` on PATH. Start the
development extension with the QOS sample.

```sh
code --new-window --extensionDevelopmentPath="$PWD/editors/vscode" "$PWD/examples/qos-virt.ph"
```

Hover over `Uart.lsr` in the load instruction to see its byte offset and
read permission. Go to Definition jumps to the field declaration.
Type `Uart.` to complete its fields. Try replacing `lsr` with `ier`.
The checker flags the read from a write-only register. Undo the edit to
clear the diagnostic.

Hover on `uart_store` at the call with `lcr` to inspect its signature,
aggregate size, register and MMIO effects and the emitted store. Go to
Definition jumps to the signature. Quoted operands resolve to parameters
in their own equation. Completion filters mnemonics by operand kind and
the selected ABI. A template error reached during expansion is marked
at the outer invocation, intervening calls and offending template line.

The default ABI is `lp64`. Select `ilp32` for [hello32](../examples/hello32.ph), `fpr-raw-rv32-v1` or `fpr-raw-rv64-v1` for the integer profiles,
or `fpr-raw-321` for the [legacy raw bridge](../test/interop/bridge.ph). Set
`phantasm.abi` and reload the window after changing either setting. Each
server process uses one ABI.

## What runs when

- A TextMate grammar colors instructions, directives, registers, labels,
  numbers, byte literals, escapes and comments immediately.
- The [JavaScript index](../editors/vscode/analysis.js) resolves routines,
  local branch labels, structs, devices, field names and storage within a
  buffer. It provides semantic tokens, hover, definition, completion and
  document symbols, even while another line is incomplete. It also detects
  duplicate declarations. Themes control how semantic token roles and
  modifiers such as `readonly` appear.
- After 180 ms without an edit, the server pipes the current buffer to
  `phantasm check --abi lp64 -` with the selected ABI. Buffers with macros use
  `listing` instead, which runs the same verifier and supplies hover previews.
  The server caches previews for the current buffer version, truncating
  each to 24 rows of 500 characters. Listings over 16 MiB fall back to
  checking alone. The CLI handles
  control flow, calling conventions, stack and register state, memory
  permissions and interrupt contracts. New edits cancel obsolete checks.
  Closing a document clears its diagnostics. No source files are written.
- Hover, navigation and highlighting never launch a compiler. If the CLI
  is missing, these features still work and the editor reports a warning.
  Field offsets in incomplete programs are provisional until the checker
  accepts the layout.

## Other editors

After installing the dependencies, associate `*.ph` with Phantasm and
launch the server over stdio. Use absolute paths when launching from
a different directory.

```sh
node editors/vscode/server.js --stdio --compiler="$(cabal list-bin exe:phantasm)" --abi=lp64
```

The server uses full-document synchronization and UTF-16 positions. It
reports the first error and its expansion sites. External symbols resolve to declarations in
the same file. Cross-file navigation, renaming and formatting are outside
this version.

## Verification

```sh
cli="$(cabal list-bin exe:phantasm)"
npm test --prefix editors/vscode
python3 test/lsp.py "$cli"
python3 test/vscode.py "$cli"
```

The last test uses the `code` command to open a temporary desktop profile.
It checks semantic tokens, navigation, field completion and a diagnostic
that appears and clears in an unsaved copy of the QOS sample.

To verify a packaged extension, run `vsce package` in `editors/vscode` and
pass the resulting VSIX path as a second argument to `test/vscode.py`.
The test installs the archive in a temporary extensions directory.
