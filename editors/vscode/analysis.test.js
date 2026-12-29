'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const tm = require('vscode-textmate');
const onig = require('vscode-oniguruma');
const { analyze, legend } = require('./analysis');

function tokens(doc) {
  const { data } = doc.semantic;
  let line = 0, start = 0;
  const result = [];
  for (let i = 0; i < data.length; i += 5) {
    line += data[i];
    start = (data[i] ? 0 : start) + data[i + 1];
    const name = doc.lines[line].slice(start, start + data[i + 2]);
    const type = legend.tokenTypes[data[i + 3]];
    assert(type && name);
    result.push([line, name, type, data[i + 4]]);
  }
  return result;
}

test('TextMate handles byte string escapes, hash, comments, directives and instructions', async () => {
  const bytes = fs.readFileSync(require.resolve('vscode-oniguruma/release/onig.wasm'));
  await onig.loadWASM(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
  const registry = new tm.Registry({
    onigLib: Promise.resolve(onig),
    loadGrammar: async () => require('./phantasm.tmLanguage.json')
  });
  const grammar = await registry.loadGrammar('source.phantasm');
  const scan = text => grammar.tokenizeLine(text, tm.INITIAL).tokens.map(t =>
    [text.slice(t.startIndex, t.endIndex), t.scopes.at(-1)]);
  const checks = [
    ['x = b"a#b\\n" # note', 'a#b', 'string.quoted'],
    ['x = b"a#b\\n" # note', '\\n', 'constant.character.escape'],
    ['x = b"a#b\\n" # note', '# note', 'comment.line'],
    ['export greet : none -> u32', 'greet', 'entity.name.function'],
    ['section bss', 'section', 'keyword.other.directive'],
    ['addi sp <- sp, -16', '-16', 'constant.numeric'],
    ['mmio lbu a0 <- Uart.data[t0]', 'data', 'variable.other.property'],
    ['jal zero, .done', '.done', 'entity.name.label'],
    ['sd 8[sp] <- ra', 'ra', 'variable.language.register']
  ];
  for (const [text, name, prefix] of checks) {
    const pairs = scan(text);
    assert(pairs.some(([word, scope]) => word === name && scope.startsWith(prefix)), JSON.stringify(pairs));
  }
  const ops = analyze('', 'lp64').complete({ line: 0, character: 0 })
    .filter(e => e.detail.includes(' <- ') || e.detail.includes('.label'));
  for (const { label } of ops) {
    assert.match(scan(label)[0][1], /^(support.function|keyword.control)/, label);
  }
  registry.dispose();
});

test('field layout, references, read-only data and semantic updates while typing', () => {
  const src = [
    'struct S = { tag:u8, length:u32 }', 'section rodata', 'sample : u8', 'sample = 1',
    'section text', 'f : *S -> u32', 'f =', '  lw a0 <- S.length[a0] # S.length',
    '  pseudo ret'
  ].join('\n');
  const doc = analyze(src, 'lp64');
  const pos = { line: 7, character: 14 };
  assert.match(doc.at(pos).detail, /offset 4/);
  assert.deepEqual(tokens(doc).filter(([i]) => i === 7), [
    [7, 'a0', 'parameter', 0], [7, 'S', 'struct', 0],
    [7, 'length', 'property', 0], [7, 'a0', 'parameter', 0]
  ]);
  assert.deepEqual(tokens(doc).find(t => t[1] === 'sample'), [2, 'sample', 'variable', 3]);
  const edited = analyze(src.replace('length:u32', 'length:u32 @12'), 'lp64');
  assert.match(edited.at(pos).detail, /offset 12/);
  assert.deepEqual(analyze(src.replace('S.length[a0]', 'S.'), 'lp64')
    .complete({ line: 7, character: 13 }).map(e => e.label), ['tag', 'length']);
});

test('labels are local, and byte strings and comments never create symbols', () => {
  const src = ['section text', 'f : none -> none', 'f =', '.again:', 'jal zero, .again',
    'g : none -> none', 'g =', '.again:', 'jal zero, .again', '# .again:', 'x = b"f # .again"'].join('\n');
  const doc = analyze(src, 'lp64');
  assert(!doc.error);
  for (const line of [4, 8]) assert.equal(doc.at({line, character: 12}).entry.range.start.line, line - 1);
  assert(!tokens(doc).some(t => t[0] >= 9));
  assert.match(analyze(src + '\n.again:', 'lp64').error.message, /Duplicate/);
});

test('all shipped examples index with the intended ABI', () => {
  const dir = path.resolve(__dirname, '../../examples');
  for (const name of fs.readdirSync(dir).filter(n => n.endsWith('.ph'))) {
    const doc = analyze(fs.readFileSync(path.join(dir, name), 'utf8'), name === 'hello32.ph' ? 'ilp32' : 'lp64');
    assert.equal(doc.error, undefined);
    assert(tokens(doc).length > 0);
  }
});

test('macro names, private labels, parameters and register-first entries have separate scopes', () => {
  const lines = [
    'outer : macro Reg Ident', "outer 'x 'name =", "  export 'name : entry () -> ()",
    "  'name:", '  .again:', "  load lbu 'x", '  jal zero, .again',
    'load : macro Load Reg', "load 'k 'x =", "  'k 'x <- 0[a0]",
    'section text', 'outer t0 go', 'f : entry () -> ()', 'f:', '  pseudo ret'
  ];
  const doc = analyze(lines.join('\n'), 'ilp32');
  assert.equal(doc.error, undefined);
  const at = (line, name) => doc.at({line, character: lines[line].indexOf(name)});
  assert.equal(at(5, 'load').entry.range.start.line, 7);
  assert.equal(at(5, 'x').entry.range.start.line, 1);
  assert.equal(at(9, 'x').entry.range.start.line, 8);
  assert.equal(at(6, 'again').entry.range.start.line, 4);
  assert.equal(at(13, 'f').entry.range.start.line, 12);
  assert.equal(at(11, 'outer').detail, lines[0]);
  assert.deepEqual(doc.complete({line: 5, character: 7}).map(e => e.label), ['lb','lbu','lh','lhu','lw']);
  assert.deepEqual(doc.complete({line: 5, character: 12}).map(e => e.label), ['x']);
  assert(tokens(doc).some(([i, n, kind, flags]) => i === 1 && n === 'x' && kind === 'parameter' && flags === 1));
});

test('each entry of a macro has its own private labels', () => {
  const src = ['pair : macro Ident Ident', "pair 'f 'g =", "  export 'f : entry () -> ()", "  'f:",
    '  jal zero, .out', '  .out:', '  pseudo ret', "  'g : entry () -> ()", "  'g:",
    '  jal zero, .out', '  .out:', '  pseudo ret', 'section text', 'pair a b'];
  const doc = analyze(src.join('\n'), 'lp64');
  assert.equal(doc.error, undefined);
  for (const line of [4, 9]) assert.equal(doc.at({line, character: 13}).entry.range.start.line, line + 1);
  src[8] = '  .out:';
  assert.match(analyze(src.join('\n'), 'lp64').error.message, /Duplicate/);
});

test('layout members and incomplete macro signatures remain editable', () => {
  const src = ['layout Pair =', '  field first : u32 @0', '  field second : u32 @4',
    'section text', '  lw a0 <- Pair.', 'broken : macro constructor', 'broken '].join('\n');
  const doc = analyze(src, 'lp64');
  assert.deepEqual(doc.complete({line: 4, character: 16}).map(e => e.label), ['first','second']);
  assert.deepEqual(doc.complete({line: 6, character: 7}), []);
});

test('word ABI completion follows XLEN', () => {
  const names = abi => analyze('', abi).complete({ line: 0, character: 0 }).map(x => x.label);
  assert.deepEqual(names('fpr-raw-rv32-v1'), names('ilp32'));
  assert.deepEqual(names('fpr-raw-rv64-v1'), names('lp64'));
  assert(!names('fpr-raw-rv32-v1').includes('ld'));
  assert(names('fpr-raw-rv64-v1').includes('ld'));
});
