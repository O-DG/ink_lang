// Robustness fuzzer for the compiler itself.
//
// Takes every test/example program, applies random mutations (delete, duplicate,
// swap and replace tokens or characters) and compiles the result. Whatever the
// input, the compiler must
//   1. never throw: bad programs produce diagnostics, not crashes;
//   2. give every diagnostic a code, a message and a position;
//   3. when it accepts a program, emit a module that the WebAssembly validator
//      accepts and JavaScript that parses.
// Accepted mutants are also *run* on both back ends (with a step budget enforced
// by a watchdog-free trick: only programs without loops/recursion keywords are
// run) and must behave identically.
//
//   node tests/robust.js [mutants=3000] [seed=1]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';
import { instantiate, InkTrap } from '../src/host.js';
import { selfDiff, libs } from './selfhost.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const N = Number(process.argv[2] ?? 3000);
let seed = Number(process.argv[3] ?? 1) >>> 0 || 1;
const rnd = (n) => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed % n; };

// importable files, so that mutants of programs with imports and modules get past the loader
for (const dir of ['tests/errors/lib', 'tests/cases/lib']) {
  for (const f of fs.readdirSync(path.join(root, dir))) if (f.endsWith('.ink')) libs.set('lib/' + f, fs.readFileSync(path.join(root, dir, f), 'utf8'));
}
const readFile = (p) => libs.get(p) ?? null;
const corpus = [];
for (const dir of ['tests/cases', 'tests/errors', 'examples']) {
  for (const f of fs.readdirSync(path.join(root, dir))) {
    if (f.endsWith('.ink') && f.includes(process.argv[4] ?? '')) corpus.push(fs.readFileSync(path.join(root, dir, f), 'utf8').split(/\r?\n/).filter((l) => !l.startsWith('//')).join('\n'));
  }
}
const FRAGMENTS = ['(', ')', '{', '}', '[', ']', '<', '>', ',', ':', '.', '..', '?', '!', '??', '->', '=', '==', '+', '-', '*', '/', '%', '+%', '<<', '>>',
  'fn', 'let', 'var', 'if', 'else', 'while', 'for', 'in', 'return', 'match', 'struct', 'enum', 'try', 'some', 'none', 'ok', 'err', 'uses', 'io', 'pub', 'import', 'as', 'geom', 'geom.', 'm.', 'geom.Shape', 'geom.area',
  'Int', 'Float', 'Str', 'Bool', 'T', 'x', 'main', '0', '1', '9223372036854775807', '-9223372036854775808', '1.5', '1e400', '"s"', "'a'", '""', '_', 'Map<Int>',
  'fn(x: Int) -> Int { return x }', '[0; 1000000000000]', 'unwrap(none)', 'len', 'push', '\n', ' ', '‮', '\u0000', 'é', '"', "'", '\\'];

function mutate(src) {
  const toks = src.split(/(\s+|[()\[\]{}<>,:.?!=+\-*/%])/).filter((t) => t !== '');
  const edits = 1 + rnd(3);
  for (let k = 0; k < edits && toks.length > 2; k++) {
    const i = rnd(toks.length);
    switch (rnd(6)) {
      case 0: toks.splice(i, 1 + rnd(3)); break;
      case 1: toks.splice(i, 0, toks[rnd(toks.length)]); break;
      case 2: { const j = rnd(toks.length); [toks[i], toks[j]] = [toks[j], toks[i]]; break; }
      case 3: toks[i] = FRAGMENTS[rnd(FRAGMENTS.length)]; break;
      case 4: toks.splice(i, 0, FRAGMENTS[rnd(FRAGMENTS.length)]); break;
      case 5: toks.splice(i, toks.length - i - rnd(4)); break; // truncate
    }
  }
  return toks.join('');
}

function runBoth(wasm, factory) {
  const outs = [];
  for (const code of [wasm, factory]) {
    let out = '', trap = null;
    try {
      instantiate(code, { stdout: (b) => { out += new TextDecoder().decode(b); }, stderr: () => {}, stdin: () => 0, now: () => 1n, args: ['p'], random: (b) => b.fill(1), fs: { open: () => 44, read: () => 0, write: () => 0, close() {} } }).run();
    } catch (e) { if (e instanceof InkTrap) trap = e.kind === 'stack overflow' ? 'stack' : e.message; else throw e; }
    outs.push(JSON.stringify([out, trap]));
  }
  return outs;
}

let accepted = 0, rejected = 0, ran = 0, failures = 0;
const fail = (what, src, extra) => { if (failures++ < 5) console.log(`FAIL: ${what}\n${extra ?? ''}\n----\n${src}\n----`); };
for (let n = 0; n < N; n++) {
  const src = mutate(corpus[rnd(corpus.length)]);
  let res, resJs;
  try {
    res = compile(src, { readFile });
    resJs = compile(src, { target: 'js', readFile });
    compile(src, { target: 'c', readFile }); // the C back end must not throw either
  } catch (e) { fail('compiler threw', src, e.stack); continue; }
  if (res.ok !== resJs.ok) { fail('back ends disagree on acceptance', src); continue; }
  { // the compiler written in Ink must agree: same diagnostics, or the same module
    const d = selfDiff(src, res, resJs);
    if (d) { fail('self-hosted compiler disagrees', src, d); continue; }
  }
  if (!res.ok) {
    rejected++;
    if (!res.diagnostics.length || res.diagnostics.some((d) => !/^E\d{4}$/.test(d.code) || !d.message || !(d.line >= 0) || !(d.col >= 0))) fail('malformed diagnostic', src, JSON.stringify(res.diagnostics));
    continue;
  }
  accepted++;
  if (!WebAssembly.validate(res.wasm)) { fail('emitted invalid WebAssembly', src); continue; }
  let factory;
  try { factory = resJs.load(); } catch (e) { fail('emitted invalid JavaScript', src, String(e)); continue; }
  // Run only mutants that cannot loop forever (no loops; recursion ends in a stack-overflow trap).
  if (res.hasMain && !/\b(while|for)\b/.test(src)) {
    try {
      const [a, b] = runBoth(res.wasm, factory);
      ran++;
      // Stack depth differs between engines' wasm and JS frames, so output before a stack overflow may differ.
      if (a !== b && !a.includes('"stack"') && !b.includes('"stack"')) fail('back ends behave differently', src, `wasm: ${a}\njs:   ${b}`);
    } catch (e) { fail('host threw', src, e.stack); }
  }
}
console.log(`robust: ${N} mutants, ${rejected} rejected with diagnostics, ${accepted} accepted (all valid), ${ran} executed on both back ends, ${failures} failures`);
process.exit(failures ? 1 : 0);
