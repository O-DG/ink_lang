// Differential fuzzer for the loop optimizations of the native (C) back end.
//
// Generates random programs made of `for` loops over Int and Float arrays whose
// indexes are sometimes out of bounds or overflow, compiles each one with the
// self-hosted compiler to C, runs the native executable, and compares its
// output and its trap (kind and line) with the reference implementation
// running the WebAssembly module.
//
//   INK_CC="zig cc" node tests/loopfuzz.js [programs=200] [seed=1]
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { compile } from '../src/compiler.js';
import { instantiate, InkTrap } from '../src/host.js';
import { selfCompile } from './selfhost.js';

const N = Number(process.argv[2] ?? 200);
let seed = BigInt(process.argv[3] ?? 1);
const CC = (process.env.INK_CC ?? 'cc').split(' ').filter(Boolean);
const rnd = (n) => { seed = (seed * 6364136223846793005n + 1442695040888963407n) & ((1n << 64n) - 1n); return Number((seed >> 33n) % BigInt(n)); };
const pick = (xs) => xs[rnd(xs.length)];

const BIG = ['9223372036854775807', '9223372036854775800', '4611686018427387904', '3037000500'];
let calm = false; // calm programs stay in bounds, so the unchecked loop versions run to completion
// an Int expression that does not change inside the loop
function inv(depth) {
  if (calm) return depth > 0 && rnd(3) === 0 ? `(${inv(0)} + ${inv(0)})` : pick(['0', '1', '2', 'k']);
  const r = rnd(10);
  if (depth <= 0 || r < 4) return pick(['0', '1', '2', '3', 'n', 'm', 'k', '5', '(0 - 1)', '(0 - 3)']);
  if (r < 5) return pick(BIG);
  return `(${inv(depth - 1)} ${pick(['+', '+', '-', '*'])} ${inv(depth - 1)})`;
}
function index() {
  const r = calm ? rnd(9) : rnd(10);
  if (r < 4) return 'j';
  if (r < 7) return `${inv(2)} + j`;
  if (r < 9) return `j + ${inv(2)}`;
  return pick(['j * 2', 'j - 1', 'n - j', 'k', 'j + j']); // not optimized: must keep working too
}
const intArr = () => pick(['a', 'b', 'c']);
const fltArr = () => pick(['x', 'y']);
function intExpr(depth) {
  const r = rnd(10);
  if (depth <= 0 || r < 3) return pick(['j', 'n', 'k', 's', '1', '7', `${intArr()}[${index()}]`]);
  if (r < 6) return `${intArr()}[${index()}]`;
  if (r < 7) return `len(${intArr()})`;
  return `(${intExpr(depth - 1)} ${pick(calm ? ['+%', '-%', '*%', '&', '^'] : ['+', '-', '*', '+%', '&', '%', '/'])} ${intExpr(depth - 1)})`;
}
function fltExpr(depth) {
  const r = rnd(10);
  if (depth <= 0 || r < 4) return pick(['f', '0.5', `${fltArr()}[${index()}]`, 'Float(j)']);
  if (r < 6) return `${fltArr()}[${index()}]`;
  return `(${fltExpr(depth - 1)} ${pick(['+', '-', '*'])} ${fltExpr(depth - 1)})`;
}
function stmt(ind, depth) {
  const r = rnd(12);
  if (r < 4) return `${ind}${intArr()}[${index()}] ${pick(['=', '=', '+=', '-='])} ${intExpr(2)}\n`;
  if (r < 7) return `${ind}${fltArr()}[${index()}] ${pick(['=', '=', '+='])} ${fltExpr(2)}\n`;
  if (r < 8) return `${ind}s = s +% ${intExpr(2)}\n`;
  if (r < 9) return `${ind}f = f + ${fltExpr(1)}\n`;
  if (r < 10 && depth > 0) return `${ind}if ${intExpr(1)} ${pick(['<', '>', '==', '!='])} ${intExpr(1)} {\n${stmt(ind + '  ', depth - 1)}${ind}}${rnd(2) ? ` else {\n${stmt(ind + '  ', depth - 1)}${ind}}` : ''}\n`;
  if (r < 11) return `${ind}let t${tmpId++} = ${intExpr(2)}\n`;
  return `${ind}${intArr()}[${index()}] = ${intArr()}[${index()}]\n`; // may alias
}
let tmpId = 0;
function program() {
  tmpId = 0;
  calm = rnd(2) === 0;
  const len = () => (calm ? 48 : pick([0, 1, 4, 8, 16, 33]));
  let src = `fn run(n: Int, m: Int, k: Int) -> Int uses io {\n  let a = [1; ${len()}]\n  let b = [2; ${len()}]\n  let c = ${rnd(3) ? `[3; ${len()}]` : 'a'}\n  let x = [0.5; ${len()}]\n  let y = ${rnd(3) ? `[1.5; ${len()}]` : 'x'}\n  var s = 0\n  var f = 0.0\n`;
  for (let l = 0, loops = 1 + rnd(3); l < loops; l++) {
    const from = calm ? pick(['0', '1', 'k']) : pick(['0', '0', '1', 'k', '(0 - 1)', 'm']);
    const to = calm ? pick(['n', '8', 'm', 'n + k']) : pick(['n', 'n', 'len(a)', 'len(x)', 'm', '8', 'n + k']);
    const outer = rnd(4) === 0;
    if (outer) src += `  for i in 0..${pick(['2', '3', 'm'])} {\n`;
    const ind = outer ? '    ' : '  ';
    src += `${ind}for j in ${from}..${to} {\n`;
    for (let i = 0, k = 1 + rnd(4); i < k; i++) src += stmt(ind + '  ', 1);
    src += `${ind}}\n`;
    if (outer) src += '  }\n';
    src += `  print(Str(s) + " " + Str(f))\n`;
  }
  src += `  for v in a { s = s +% v }\n  for v in b { s = s +% v * 3 }\n  for v in c { s = s +% v * 5 }\n  for v in x { f = f + v }\n  for v in y { f = f + v }\n  print(Str(s) + " " + Str(f))\n  return s\n}\n`;
  const args = () => (calm ? `${pick([0, 1, 4, 8, 16, 33, 40])}, ${pick([0, 1, 2, 5])}, ${pick([0, 1, 3])}` : `${pick([0, 1, 4, 8, 16, 33, 40])}, ${pick([0, 1, 2, 5])}, ${pick([0, 1, 3, -2])}`);
  src += `fn main() uses io {\n  let r = run(${args()})\n  print(Str(r))\n}\n`;
  return src;
}

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ink-loopfuzz-'));
let traps = 0, versioned = 0, failures = 0;
for (let n = 0; n < N; n++) {
  const src = program();
  const ref = compile(src);
  if (!ref.ok) { console.log('GENERATOR BUG (does not compile):', ref.diagnostics[0], '\n' + src); process.exit(1); }
  let want = '', wantTrap = '';
  try { instantiate(ref.wasm, { stdout: (b) => { want += new TextDecoder().decode(b); } }).run(); } catch (e) { if (!(e instanceof InkTrap)) throw e; wantTrap = e.message; }
  const c = selfCompile(src, 'c');
  const text = Buffer.from(c.wasm).toString('utf8');
  // a pre-check inside the user's function (the runtime and the prelude contain the helper and versioned loops too)
  const defs = [...text.matchAll(/^static \w+ f_run\w*\(.*\) \{$/gm)];
  const start = defs.length ? defs[defs.length - 1].index : text.length;
  if (text.slice(start, text.indexOf('\n}\n', start)).includes(' = ink_subo(')) versioned++;
  const base = path.join(dir, `p${n}`);
  fs.writeFileSync(base + '.c', text);
  const cc = spawnSync(CC[0], [...CC.slice(1), '-O1', '-ffp-contract=off', '-o', base + '.exe', base + '.c'], { encoding: 'utf8' });
  if (cc.status !== 0) { console.log('C COMPILER FAILED\n', cc.stderr.split('\n').filter((l) => l.includes('error')).slice(0, 5).join('\n'), '\n' + src); process.exit(1); }
  const run = spawnSync(base + '.exe', [], { encoding: 'utf8' });
  const got = run.stdout.replace(/\r/g, '');
  const m = /runtime error: (.*)/.exec(run.stderr);
  const gotTrap = m ? m[1].trim() : '';
  if (wantTrap) traps++;
  if (got !== want || gotTrap !== wantTrap || run.status !== (wantTrap ? 3 : 0)) {
    failures++;
    console.log(`MISMATCH (program ${n})\n--- reference: ${JSON.stringify(want)} trap [${wantTrap}]\n--- native:    ${JSON.stringify(got)} trap [${gotTrap}] status ${run.status}\n${src}`);
    if (failures >= 3) break;
  }
  fs.rmSync(base + '.c'); fs.rmSync(base + '.exe', { force: true });
}
fs.rmSync(dir, { recursive: true, force: true });
console.log(`loopfuzz: ${N} programs (${versioned} with a versioned loop, ${traps} trapping), ${failures} mismatches`);
process.exit(failures ? 1 : 0);
