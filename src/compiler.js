// Ink compiler driver. Pure ECMAScript, no dependencies: runs in Node, Deno,
// Bun and browsers alike.
import { InkError } from './diag.js';
import { parse } from './parser.js';
import { check, tstr } from './checker.js';
import { generate } from './codegen.js';
import { generateJs } from './codegen_js.js';
import { generateC } from './codegen_c.js';
import { PRELUDE } from './prelude.js';

export const VERSION = '0.2.0';

function preludeItems() {
  // The prelude is re-parsed for each compilation because checking annotates the AST.
  const items = parse(PRELUDE, '<prelude>');
  for (const it of items) it.prelude = true;
  return items;
}

// Resolves an import path relative to the importing file. Paths use '/' and
// may not escape upwards past the root with an absolute path.
function resolvePath(from, rel) {
  const parts = from.split('/').filter((seg) => seg !== '.').slice(0, -1);
  for (const seg of rel.split('/')) {
    if (seg === '' || seg === '.') continue;
    if (seg === '..') { if (parts.length && parts[parts.length - 1] !== '..') parts.pop(); else parts.push('..'); } else parts.push(seg);
  }
  return parts.join('/');
}

// If the program could reach the network: the first reachable user function
// that declares `net` or uses a function that does (directly, in an anonymous
// function, or as a function value). Mirrors net_user in compiler/main.ink.
function findNetUser(fns) {
  const reach = new Set();
  const work = [];
  for (const f of fns.values()) if (!f.prelude && (f.name === 'main' || f.pub)) { reach.add(f.name); work.push(f); }
  while (work.length) {
    const f = work.pop();
    for (const c of f.calls) if (!reach.has(c)) { reach.add(c); work.push(fns.get(c)); }
  }
  const live = [...fns.values()].filter((f) => reach.has(f.name));
  if (!live.some((f) => [...f.intr].some((i) => i.startsWith('__net_')))) return null;
  let first = null;
  for (const f of live) {
    if (f.prelude) continue;
    first ??= f;
    if (f.effects.has('net') || [...f.calls].some((c) => fns.get(c)?.effects.has('net'))) return f;
  }
  return first;
}

/**
 * Compile Ink source text.
 * @param {string} source  text of the root file
 * @param {{ file?: string, readFile?: (path: string) => (string | null), target?: 'wasm' | 'js' | 'c' }} [opts]
 *        `target: 'js'` selects the JavaScript back end (result has `js` and `load()` instead of `wasm`);
 *        `target: 'c'` selects the native back end (result has `c`, a self-contained C99 source file).
 *        `file` is the root file's path (used in diagnostics and to resolve imports);
 *        `readFile` loads imported files and returns null if a file does not exist.
 * @returns {{ ok: boolean, diagnostics: object[], sources: Record<string, string>, wasm?: Uint8Array,
 *            capabilities?: string[], imports?: string[], exports?: string[], api?: object[] }}
 */
export function compile(source, opts = {}) {
  const sources = {};
  try {
    return compile1(source, opts, sources);
  } catch (e) {
    // Pathologically nested input must produce a diagnostic, not crash the compiler.
    if (e instanceof RangeError && /call stack|string length|array length/i.test(e.message)) {
      return { ok: false, sources, diagnostics: [new InkError('E0101', 'program is nested too deeply for the compiler', { line: 1, col: 1 }, 'split deeply nested expressions or blocks into separate functions').toJSON()] };
    }
    throw e;
  }
}

function compile1(source, opts, sources) {
  const root = (opts.file ?? 'main.ink').replace(/\\/g, '/');
  const diags = [];
  const items = [];
  const files = [root];
  const mods = new Map([['<prelude>', ''], [root, '']]); // module name of every file ('' = imported without `as`)
  sources[root] = source;
  // Load the root file and, breadth-first, everything it imports (each file once).
  for (let i = 0; i < files.length; i++) {
    const file = files[i];
    let parsed;
    try {
      parsed = parse(sources[file], file, mods.get(file));
    } catch (e) {
      if (!(e instanceof InkError)) throw e;
      e.file = file;
      diags.push(e.toJSON());
      continue;
    }
    for (const it of parsed) {
      if (it.kind !== 'import') {
        if (i > 0 && it.kind === 'fn' && (it.name === 'main' || it.name === `${mods.get(file)}.main`)) {
          diags.push(new InkError('E0311', `imported file '${file}' defines 'main'; only the root file may`, it.pos, 'move shared code into a file without main').toJSON());
        } else items.push(it);
        continue;
      }
      const fail = (msg, hint) => diags.push(new InkError('E0207', msg, it.pos, hint).toJSON());
      if (!it.path.endsWith('.ink') || it.path.startsWith('/') || /^[A-Za-z]:|\\/.test(it.path)) {
        fail(`invalid import path '${it.path}'`, "imports are relative paths with '/' separators ending in .ink, e.g. import \"lib/util.ink\"");
        continue;
      }
      const target = resolvePath(file, it.path);
      if (files.includes(target)) {
        if (mods.get(target) !== it.as) fail(`file '${target}' is imported in two different ways`, 'every import of a file must use the same `as` name (or none)');
        continue;
      }
      if (it.as && [...mods.values()].includes(it.as)) { fail(`module name '${it.as}' is already used for another file`, 'choose a different name after `as`'); continue; }
      const text = opts.readFile ? opts.readFile(target) : null;
      if (typeof text !== 'string') { fail(`cannot find imported file '${target}'`, opts.readFile ? 'the path is relative to the importing file' : 'this compiler instance was not given a readFile function'); continue; }
      sources[target] = text;
      files.push(target);
      mods.set(target, it.as);
    }
  }
  if (diags.length) return { ok: false, diagnostics: diags, sources };

  const prog = check([...preludeItems(), ...items], mods);
  if (prog.errors.length) return { ok: false, diagnostics: prog.errors.map((e) => e.toJSON()), sources };
  // sockets exist only in native programs built by the self-hosted compiler
  const netUser = findNetUser(prog.fns);
  if (netUser) {
    const target = opts.target ?? 'wasm';
    return { ok: false, sources, diagnostics: [new InkError('E0402', `the 'net' effect is only available in native programs (C back end), not for --target=${target}`, netUser.decl.pos, 'build without --target, or keep the network code out of this program').toJSON()] };
  }
  let out;
  try {
    out = opts.target === 'js' ? generateJs(prog, { files }) : opts.target === 'c' ? generateC(prog, { files }) : generate(prog, { files });
  } catch (e) {
    if (!e.inkTooBig) throw e;
    return { ok: false, sources, diagnostics: [new InkError('E0101', `function '${e.inkTooBig}' is too large for WebAssembly (more than 50000 local variables)`, { line: 1, col: 1 }, 'split the function into smaller functions').toJSON()] };
  }
  const api = [];
  for (const f of prog.fns.values()) {
    if (f.prelude || f.tmpl) continue;
    api.push({
      name: f.name,
      file: f.decl.pos.file,
      params: f.params.map((p) => ({ name: p.name, type: tstr(p.ty) })),
      returns: f.ret.k === 'unit' ? null : tstr(f.ret),
      effects: [...f.effects],
      exported: f.pub || f.name === 'main',
    });
  }
  return { ok: true, diagnostics: [], sources, files, hasMain: prog.fns.has('main') && !prog.fns.get('main').prelude, api, ...out };
}
