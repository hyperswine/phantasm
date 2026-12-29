'use strict';

const { execFile } = require('node:child_process');
const { createConnection, TextDocumentSyncKind, Range } = require('vscode-languageserver/node');
const { analyze, legend } = require('./analysis');

const connection = createConnection();
const documents = new Map();
const option = (name, fallback) => process.argv.find(a => a.startsWith(name + '='))?.slice(name.length + 1) || fallback;
const compiler = option('--compiler', 'phantasm');
const abi = option('--abi', 'lp64');

connection.onInitialize(() => ({
  capabilities: {
    textDocumentSync: { openClose: true, change: TextDocumentSyncKind.Full },
    hoverProvider: true, definitionProvider: true, documentSymbolProvider: true,
    completionProvider: { triggerCharacters: ['.', '&', "'", ' '] },
    semanticTokensProvider: { legend, full: true }
  }
}));

// Parsec counts code points with tab stops every eight columns. LSP counts UTF-16 units.
function diagnostic(stderr, lines) {
  const match = /^-:(\d+)(?::(\d+))?:\s*(.*)$/s.exec(stderr.trim());
  if (!match) return null;
  const row = Number(match[1]) - 1;
  const line = lines[row] || '';
  let start = line.length - line.trimStart().length, end = line.length;
  if (match[2]) {
    start = 0;
    let column = 1;
    for (const c of line) {
      if (column >= Number(match[2])) break;
      column += c === '\t' ? 8 - (column - 1) % 8 : 1;
      start += c.length;
    }
    end = start + (start === line.length ? 0 : line.codePointAt(start) > 0xffff ? 2 : 1);
  }
  return { range: Range.create(row, start, row, end), message: match[3] };
}

// Each expanded row carries the whole source chain. Report the invocation
// and each nested template site without interpreting compiler type errors.
function diagnostics(issue, doc) {
  if (!issue) return [];
  const primary = { source: 'phantasm', severity: 1, ...issue };
  const result = [primary];
  let message = issue.message;
  for (;;) {
    const match = /^in \w+#\d+ -> line (\d+): (.*)$/s.exec(message);
    if (!match) break;
    const row = Number(match[1]) - 1, line = doc.lines[row];
    if (line === undefined) break;
    message = match[2];
    result.push({ ...primary, range: Range.create(row, line.length - line.trimStart().length, row, line.length),
      message: 'Expanded at line ' + (issue.range.start.line + 1) + ': ' + message });
  }
  return result;
}

// Bound preview sizes even for repeated nested expansions. Each key is a
// source call site, so two invocations of the same macro stay independent.
function previews(listing) {
  const byLine = new Map(), totals = new Map();
  const append = (line, row) => {
    const rows = byLine.get(line) || [];
    if (rows.length < 24) rows.push(row.slice(0, 500));
    else if (rows.length === 24) rows.push('…');
    byLine.set(line, rows);
  };
  for (const row of listing.split('\n')) {
    const total = /^macro-total (\w+) /.exec(row);
    if (total) totals.set(total[1], row);
    const summary = /^  macro \w+#\d+ line (\d+) /.exec(row);
    if (summary) append(Number(summary[1])-1, row.trim());
    for (const site of row.matchAll(/(\d+): in \w+#\d+ -> line /g))
      append(Number(site[1])-1, row.trim());
  }
  return { byLine, totals };
}

function cancel(doc) {
  if (!doc) return;
  clearTimeout(doc.timer);
  doc.child?.kill();
}

function update({ uri, text, version }) {
  cancel(documents.get(uri));
  const doc = { version, ...analyze(text, abi) };
  documents.set(uri, doc);
  const publish = issue => {
    if (documents.get(uri) !== doc) return; // May already have closed or reopened.
    connection.sendDiagnostics({ uri, version, diagnostics: diagnostics(issue, doc) });
  };

  if (doc.error || !text.trim()) return publish(doc.error);
  function check(command) {
    doc.child = execFile(compiler, [command, '--abi', abi, '-'],
      { timeout: 10000, maxBuffer: 16 * 1024 * 1024, cwd: __dirname },
      (err, stdout, stderr) => {
        doc.child = null;
        if (documents.get(uri) !== doc) return;
        if (!err) {
          if (command === 'listing') doc.preview = previews(stdout);
          return publish();
        }
        if (command === 'listing' && err.code === 'ERR_CHILD_PROCESS_STDIO_MAXBUFFER')
          return check('check');
        const issue = err.code === 1 && diagnostic(stderr, doc.lines);
        publish(issue || {
          range: Range.create(0, 0, 0, 0), severity: 2,
          message: err.code === 'ENOENT'
            ? 'Cannot find Phantasm. Set phantasm.compilerPath or put phantasm on PATH.'
            : 'Phantasm check failed: ' + (stderr.trim() || err.message)
        });
      });
    // A cancelled checker may close its pipe before consuming the whole buffer.
    doc.child.stdin.on('error', e => {
      if (e.code !== 'EPIPE') connection.console.error(e.message);
    });
    doc.child.stdin.end(text);
  }
  doc.timer = setTimeout(() => check(/:\s*macro\b/.test(text) ? 'listing' : 'check'), 180);
}

connection.onDidOpenTextDocument(({ textDocument }) => update(textDocument));
connection.onDidChangeTextDocument(({ textDocument, contentChanges }) => {
  const doc = documents.get(textDocument.uri);
  const change = contentChanges.at(-1);
  if (doc && textDocument.version > doc.version && change && !change.range) {
    update({ ...textDocument, text: change.text });
  }
});
connection.onDidCloseTextDocument(({ textDocument: { uri } }) => {
  cancel(documents.get(uri));
  documents.delete(uri);
  connection.sendDiagnostics({ uri, diagnostics: [] });
});
connection.onShutdown(() => {
  documents.forEach(cancel);
  documents.clear();
});

const document = params => documents.get(params.textDocument.uri);
connection.onHover(p => {
  const doc = document(p);
  const token = doc?.at(p.position);
  if (!token?.detail) return null;
  const info = [token.detail];
  if (token.entry?.type === 'macro' && doc.preview) {
    const total = doc.preview.totals.get(token.name);
    if (total) info.push(total);
    const rows = token.invocation && doc.preview.byLine.get(p.position.line);
    if (rows) info.push(...rows);
  }
  return { range: token.range, contents: { kind: 'plaintext', value: info.join('\n') } };
});
connection.onDefinition(p => {
  const entry = document(p)?.at(p.position)?.entry;
  return entry ? { uri: p.textDocument.uri, range: entry.range } : null;
});
connection.onCompletion(p => document(p)?.complete(p.position) || []);
connection.onDocumentSymbol(p => document(p)?.symbols || []);
connection.onRequest('textDocument/semanticTokens/full', p => document(p)?.semantic || { data: [] });
connection.listen();
