'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');
const vscode = require('vscode');

async function waitFor(read, label) {
  for (let n = 0; n < 100; ++n) {
    const value = await read();
    if (value) return value;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  throw new Error('Timed out waiting for ' + label);
}

exports.run = async () => {
  const doc = await vscode.workspace.openTextDocument(
    path.resolve(__dirname, '../../examples/qos-virt.ph'));
  assert.equal(doc.languageId, 'phantasm');
  const text = doc.getText();
  const at = doc.positionAt(text.indexOf('Uart.lsr') + 6);
  await vscode.window.showTextDocument(doc);
  const extension = vscode.extensions.getExtension('hyperswine.phantasm-language');
  assert(extension, 'Could not find Phantasm extension');
  await waitFor(() => extension.isActive, 'language client activation');
  const query = (what, where) =>
    vscode.commands.executeCommand('vscode.execute' + what + 'Provider', doc.uri, where);
  const hover = await waitFor(async () => (await query('Hover', at))?.[0], 'field hover');
  const value = hover.contents.map(c => c.value).join(' ').replace(/&nbsp;|\u00a0/g, ' ');
  assert.match(value, /offset 5/);
  const [definition] = await query('Definition', at);
  assert.equal((definition.targetSelectionRange || definition.range).start.line, 2);
  const choices = await query('CompletionItem', doc.positionAt(text.indexOf('Uart.lsr') + 5));
  assert(choices.items.some(item => item.label === 'lsr'));

  const semantic = what => vscode.commands.executeCommand('vscode.provideDocumentSemanticTokens' + what, doc.uri);
  const legend = await semantic('Legend');
  const { data } = await semantic('');
  let line = 0, character = 0;
  const marked = [];
  for (let i = 0; i < data.length; i += 5) {
    line += data[i];
    character = (data[i] ? 0 : character) + data[i+1];
    const name = doc.lineAt(line).text.slice(character, character + data[i+2]);
    const type = legend.tokenTypes[data[i+3]];
    const flags = legend.tokenModifiers.filter((_, j) => data[i+4] & (1 << j));
    marked.push({ line, name, type, flags });
  }
  assert(marked.some(t => t.line === at.line && t.name === 'lsr' &&
    t.type === 'property' && t.flags.includes('readonly')));
  assert(marked.some(t => t.name === 'greet' && t.type === 'function' && t.flags.includes('declaration')));
  assert(!marked.some(t => t.line === 0));

  const macroAt = doc.positionAt(text.indexOf('uart_store sb lcr') + 2);
  await waitFor(async () => (await query('Hover', macroAt))?.some(h =>
    h.contents.some(c => c.value.includes('inclusive-bytes=12') && c.value.includes('MMIO'))),
    'macro expansion preview');
  assert(marked.some(t => t.name === 'uart_store' && t.type === 'macro'));
  assert(marked.some(t => t.name === 'field' && t.type === 'parameter'));
  // Only change a disposable buffer, never the checked-in example.
  const copy = await vscode.workspace.openTextDocument({
    language: 'phantasm', content: text.replace('Uart.lsr', 'Uart.ier')
  });
  const editor = await vscode.window.showTextDocument(copy);
  const diagnostics = () => vscode.languages.getDiagnostics(copy.uri).filter(d => d.source === 'phantasm');
  await waitFor(() => diagnostics().some(d => d.message.includes('write-only')), 'MMIO error');
  const start = copy.getText().indexOf('Uart.ier');
  assert(await editor.edit(edit => edit.replace(
    new vscode.Range(copy.positionAt(start), copy.positionAt(start + 8)), 'Uart.lsr')));
  await waitFor(() => !diagnostics().length, 'diagnostic clearing');
  if (process.env.PHANTASM_TEST_RESULT) {
    require('node:fs').writeFileSync(process.env.PHANTASM_TEST_RESULT, 'passed\n', { flag: 'wx' });
  }
  console.log('Phantasm VS Code hover, definition, completion and live diagnostics passed');
};
