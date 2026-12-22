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
    completionProvider: { triggerCharacters: ['.', '&'] },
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
    connection.sendDiagnostics({ uri, version, diagnostics: issue ?
      [{ source: 'phantasm', severity: 1, ...issue }] : [] });
  };

  if (doc.error || !text.trim()) return publish(doc.error);
  doc.timer = setTimeout(() => {
    doc.child = execFile(compiler, ['check', '--abi', abi, '-'], { timeout: 10000, cwd: __dirname },
      (err, stdout, stderr) => {
        doc.child = null;
        if (!err) return publish();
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
  }, 180);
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
  const token = document(p)?.at(p.position);
  return token?.detail ? { range: token.range, contents: { kind: 'plaintext', value: token.detail } } : null;
});
connection.onDefinition(p => {
  const entry = document(p)?.at(p.position)?.entry;
  return entry ? { uri: p.textDocument.uri, range: entry.range } : null;
});
connection.onCompletion(p => document(p)?.complete(p.position) || []);
connection.onDocumentSymbol(p => document(p)?.symbols || []);
connection.onRequest('textDocument/semanticTokens/full', p => document(p)?.semantic || { data: [] });
connection.listen();
