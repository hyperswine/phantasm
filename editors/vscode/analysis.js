'use strict';

// A tolerant, line-oriented index. Store positions in JS string offsets (UTF-16).
// Never infer register facts or prove control flow here. The CLI owns those.
const { Range, SymbolKind, SemanticTokensBuilder } = require('vscode-languageserver/node');
const legend = {
  tokenTypes: ['function', 'struct', 'property', 'variable', 'namespace', 'enumMember', 'parameter', 'type', 'macro'],
  tokenModifiers: ['declaration', 'readonly']
};
const kinds = {
  macro: SymbolKind.Function, parameter: SymbolKind.Variable,
  function: SymbolKind.Function, struct: SymbolKind.Struct, property: SymbolKind.Field,
  variable: SymbolKind.Variable, namespace: SymbolKind.Object, enumMember: SymbolKind.Constant
};
const register = new Map([
  ['zero', 'Constant zero'], ['ra', 'Return address'], ['sp', 'Stack pointer, 16-byte aligned']
]);
for (const [prefix, count, role] of [['a', 8, 'Argument'], ['t', 7, 'Caller-saved temporary'], ['s', 12, 'Callee-saved']]) {
  for (let i = 0; i < count; ++i) register.set(prefix + i, role + ' register');
}
register.set('a0', 'First argument and result register');

const isRV32 = abi => abi === 'ilp32' || abi === 'fpr-raw-rv32-v1';

function vocabulary(abi, csr) {
  const words = new Map(register);
  const add = (names, operands) => {
    for (const name of names.split(' ')) words.set(name, (name + ' ' + operands).trim());
  };
  add('add sub and or xor sll srl sra slt sltu', 'rd <- rs1, rs2');
  add('addi andi ori xori slti sltiu slli srli srai', 'rd <- rs, immediate');
  add('beq bne blt bge bltu bgeu', 'rs1, rs2, .label');
  add('lb lbu lh lhu lw', 'rd <- offset[base]');
  add('sb sh sw', 'offset[base] <- rs');
  if (!isRV32(abi)) {
    add('ld lwu', 'rd <- offset[base]');
    add('sd', 'offset[base] <- rs');
    add('addw subw sllw srlw sraw', 'rd <- rs1, rs2');
    add('addiw slliw srliw sraiw', 'rd <- rs, immediate');
  }
  add('jal', 'zero, .label');
  add('lui', 'rd <- unsigned 20-bit field');
  add('fence', 'iorw, iorw');
  add('macro layout field pad entry section struct registers device extension extern export array reserve mmio', '');
  words.set('pseudo lla', 'Materialize a local data address');
  words.set('pseudo mmio', 'Materialize a device base');
  words.set('pseudo call', 'Call a routine, invalidating caller-saved registers');
  words.set('pseudo ret', 'Return with the entry stack and saved registers restored');
  if (csr) {
    add('trap csrr csrw mret', '');
    words.set('pseudo irq_save', 'Save and clear the local interrupt enable bit');
    words.set('pseudo irq_restore', 'Restore the saved interrupt enable bit');
  }
  return words;
}

function tokenize(text, line) {
  const tokens = [];
  for (const match of text.matchAll(/[#"]|b"|[A-Za-z_]\w*|0x[\da-fA-F]+|\d+|<-|->|\S/gu)) {
    const [name] = match;
    // Byte literals occupy the rest of a declaration. Ignore punctuation inside them.
    if (name === '#' || name.endsWith('"')) return { tokens, end: match.index };
    const start = match.index;
    tokens.push({ name, range: Range.create(line, start, line, start + name.length) });
  }
  return { tokens, end: text.length };
}

const families = {
  __proto__: null,
  Load: 'lb lbu lh lhu lw lwu ld'.split(' '),
  Store: 'sb sh sw sd'.split(' '),
  Binary: 'add sub and or xor sll srl sra slt sltu addw subw sllw srlw sraw'.split(' '),
  Imm: 'addi andi ori xori slti sltiu slli srli srai addiw slliw srliw sraiw'.split(' '),
  Branch: 'beq bne blt bge bltu bgeu'.split(' ')
};

function analyze(text, abi) {
  const globals = new Map(), types = new Map(), entries = [];
  const lines = text.split(/\r\n?|\n/);
  const macros = new Map();
  let template, layout;
  let labels = new Map(), section, csr = false, error;

  function define(table, token, type, detail, options = {}) {
    if (!token || !/^[A-Za-z_]\w*$/.test(token.name)) return;
    const name = token.name;
    const entry = { name, type, detail, range: token.range, ...options };
    if (table.has(name)) error ??= { range: token.range, message: 'Duplicate declaration of ' + name };
    table.set(name, entry);
    entries.push(entry);
    token.declaration = true;
    token.entry = entry;
    return entry;
  }

  const rows = lines.map((line, row) => {
    const { tokens, end } = tokenize(line, row);
    const names = tokens.map(t => t.name);
    const [first, second] = names;
    const detail = line.slice(0, end).trim();
    // A signature and equation share one lexical scope. Only the
    // indented template body can see its parameters and private labels.
    if (first && !/^\s/.test(line)) {
      if (template && !template.equation && first === template.name && names.at(-1) === '=') {
        template.equation = true;
        tokens[0].entry = template;
        let slot = 0;
        tokens.forEach((t, i) => {
          if (names[i-1] !== "'") return;
          const kind = template.sorts[slot++];
          define(template.params, t, 'parameter', "'" + t.name + ' : ' + kind, { kind });
        });
      } else {
        template = undefined;
      }
      layout = undefined;
    }
    if (second === ':' && names[2] === 'macro') {
      template = define(macros, tokens[0], 'macro', detail,
        { sorts: names.slice(3), params: new Map(), labels: new Map() });
    } else if (template) {
      // Each entry a macro emits has its own labels. An extern has no body.
      if (first !== 'extern' && /:\s*entry\s*\(/.test(detail)) template.labels = new Map();
      if (first === '.' && names[2] === ':')
        define(template.labels, tokens[1], 'enumMember', 'Private macro label', { full: '.' + second });
    } else if (first === 'layout') {
      layout = define(types, tokens[1], 'struct', detail, { fields: new Map() });
    } else if (layout && first === 'field') {
      define(layout.fields, tokens[1], 'property', detail, { full: layout.name + '.' + second });
    } else if (first === 'section') {
      section = second;
      labels = new Map();
    } else if (first === 'extension' && second === 'zicsr') {
      csr = true;
    } else if (first === 'struct' || first === 'registers') {
      const fields = new Map();
      define(types, tokens[1], 'struct', detail, { fields });
      let offset = 0;
      for (let i = 2; i < names.length; ++i) {
        if (names[i+1] !== ':' || !/^u(8|16|32|64)$/.test(names[i+2])) continue;
        const width = Number(names[i+2].slice(1)) / 8;
        const explicit = names[i+3] === '@';
        offset = explicit ? Number(names[i+4]) : Math.ceil(offset / width) * width;
        const access = names[i + (explicit ? 5 : 3)];
        const permission = { ro: 'read-only', wo: 'write-only', rw: 'read/write' }[access];
        const full = second + '.' + names[i];
        const info = full + ' : ' + names[i+2] + ' at byte offset ' + offset +
          (permission ? ' (' + permission + ')' : '');
        define(fields, tokens[i], 'property', info, { full, readonly: access === 'ro' });
        offset += width;
      }
    } else if (first === 'device') {
      define(globals, tokens[1], 'namespace', detail, { readonly: true });
    } else if (first === '.' && names[2] === ':') {
      define(labels, tokens[1], 'enumMember', 'Local branch target', { full: '.' + second });
    } else if (second === ':' && names.length === 2) {
      // An entry label refers back to its contract, as a routine equation does.
      tokens[0].entry = globals.get(first);
    } else if (['export', 'extern', 'trap'].includes(first) || second === ':') {
      const routine = second !== ':' || section === 'text' || names.includes('->');
      if (routine && first !== 'extern') labels = new Map();
      define(globals, tokens[second === ':' ? 0 : 1], routine ? 'function' : 'variable', detail,
        { trap: first === 'trap', readonly: !routine && section === 'rodata' });
    }
    return { tokens, labels: template?.labels || labels, params: template?.params, end };
  });

  const words = vocabulary(abi, csr);
  const builder = new SemanticTokensBuilder();
  // Resolve forward references only after every routine has its own label table.
  for (const { tokens, labels, params } of rows) {
    tokens.forEach((token, i) => {
      const { name, range } = token;
      const prev = tokens[i-1]?.name, next = tokens[i+1]?.name;
      if (!/^[A-Za-z_]/.test(name)) return;
      if (!token.entry) {
        if (prev === "'") token.entry = params?.get(name);
        else if (i === 0 && macros.has(name) && next !== '=') {
          token.entry = macros.get(name);
          token.invocation = true;
        } else if (prev === '.') {
          token.entry = tokens[i-2]?.name === ',' || tokens[0]?.invocation ? labels.get(name)
            : types.get(tokens[i-2]?.name)?.fields.get(name);
        } else if (next === '.' || prev === ':' || prev === '*' || prev === 'mut') {
          token.entry = types.get(name);
        } else if (tokens[0]?.invocation) {
          const sort = tokens[0].entry.sorts[i-1];
          if (sort === 'Type') token.entry = types.get(name);
          if (sort === 'Ident') {
            token.entry = labels.get(name) || globals.get(name) || types.get(name);
            if (!token.entry) {
              const fields = [...types.values()].map(t => t.fields.get(name)).filter(Boolean);
              if (fields.length === 1) token.entry = fields[0];
            }
          }
        } else if (prev === '&' || prev === 'call' || next === '=') {
          token.entry = globals.get(name);
        }
      }
      let type = token.entry?.type;
      if (!type && register.has(name)) type = /^a\d$/.test(name) ? 'parameter' : 'variable';
      if (!type && /^(u8|u16|u32|u64|none)$/.test(name)) type = 'type';
      if (!type && prev === 'pseudo') type = 'macro';
      token.detail = token.entry?.detail || words.get(prev === 'pseudo' ? 'pseudo ' + name : name);
      if (type) builder.push(range.start.line, range.start.character, name.length,
        legend.tokenTypes.indexOf(type), (token.declaration ? 1 : 0) | (token.entry?.readonly || name === 'zero' ? 2 : 0));
    });
  }

  function at({ line, character }) {
    return rows[line]?.tokens.find(t => t.range.start.character <= character && character < t.range.end.character);
  }
  function complete({ line, character }) {
    if (!rows[line] || character > rows[line].end) return [];
    const left = lines[line].slice(0, character);
    const prefix = left.match(/\w*$/)[0];
    const before = left.slice(0, character - prefix.length).trim();
    const member = before.match(/(\w+)\s*\.$/);
    let items;
    const args = before.replace(/\{\{.*?\}\}/g, 'symbol').split(/\s+/);
    const macro = macros.get(args[0]);
    const slot = before.endsWith("'") && args.at(-1) === "'" ? args.length - 2 : args.length - 1;
    const sort = macro?.sorts[slot];
    if (before.endsWith("'")) {
      items = [...(rows[line].params?.values() || [])].filter(p =>
        !sort || p.kind === sort || (sort === 'Instr' && families[p.kind]) ||
        (p.kind === 'Instr' && families[sort]));
    } else if (sort && !before.endsWith('.')) {
      const choices = names => names.map(name => ({ name, detail: words.get(name) || sort }));
      if (sort === 'Reg') items = choices([...register.keys()]);
      else if (sort === 'Type') items = [...types.values(), ...choices(isRV32(abi) ?
        ['u8','u16','u32'] : ['u8','u16','u32','u64'])];
      else if (sort === 'Ident') items = [...rows[line].labels.values(), ...globals.values(),
        ...types.values(), ...[...types.values()].flatMap(t => [...t.fields.values()])];
      else if (sort === 'Val') items = choices(['0','1','-1']);
      else items = choices((sort === 'Instr' ? Object.values(families).flat() :
        families[sort] || []).filter(n => words.has(n)));
    } else if (member && !macro) items = [...(types.get(member[1])?.fields.values() || [])];
    else if (before.endsWith('.')) items = [...rows[line].labels.values()];
    else if (before === 'pseudo call') items = [...globals.values()].filter(e => e.type === 'function' && !e.trap);
    else if (before.endsWith('&')) items = [...globals.values()].filter(e =>
      e.type === (before.startsWith('pseudo mmio') ? 'namespace' : 'variable'));
    else if (before === 'pseudo') items = [...words].filter(([n]) => n.startsWith('pseudo '))
      .map(([n, detail]) => ({ name: n.slice(7), detail }));
    else items = [...macros.values(), ...globals.values(), ...types.values(), ...Array.from(words, ([name, detail]) => ({ name, detail }))];
    return items.filter(e => e.name.startsWith(prefix)).map(e => ({ label: e.name, detail: e.detail }));
  }
  return {
    at, complete, lines, error, semantic: builder.build(),
    symbols: entries.map(e => ({ name: e.full || e.name, kind: kinds[e.type], range: e.range, selectionRange: e.range }))
  };
}

module.exports = { analyze, legend };
