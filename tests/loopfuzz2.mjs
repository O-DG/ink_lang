// Differential fuzzer for the loop optimizations of the native back end and the
// WebAssembly back end (loop versioning, invariant hoisting, registers): the same
// random programs as tests/loopfuzz.js (for loops over Int and Float arrays whose
// indexes are sometimes out of bounds or overflow), compiled by build/ink. The
// reference is the C back end (checked by tests/loopfuzz.js); the native
// executable and the WebAssembly module must print the same and trap with the
// same message (kind and line).
//
//   INK_CC="zig cc" node tests/loopfuzz2.mjs [programs=200] [seed=1]
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { instantiate } from '../playground/host.js';

const root = path.resolve(import.meta.dirname, '..');
const INK = fs.existsSync(path.join(root, 'build/ink.exe')) ? path.join(root, 'build/ink.exe') : path.join(root, 'build/ink');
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

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ink-loopfuzz2-'));
const EXE = process.platform === 'win32' ? '.exe' : '';
const INK_USE = process.env.INK ?? INK;
let traps = 0, failures = 0;
function inkBuild(args) {
  const r = spawnSync(INK_USE, args, { encoding: 'utf8', cwd: dir });
  if (r.status !== 0) { console.log('INK BUILD FAILED', args.join(' '), '\n', r.stdout, r.stderr); process.exit(1); }
}
function runExe(file) {
  const r = spawnSync(file, [], { encoding: 'utf8' });
  const m = /runtime error: (.*)/.exec(r.stderr);
  return { out: r.stdout.replace(/\r/g, ''), trap: m ? m[1].trim() : '', status: r.status };
}
async function runWasm(file) {
  let out = '', trap = '';
  try {
    const inst = await instantiate(fs.readFileSync(file), { stdout: (b) => { out += new TextDecoder().decode(b); } });
    await inst.run();
  } catch (e) {
    if (!e || !e.kind) throw e;
    trap = e.message;
  }
  return { out, trap };
}
for (let n = 0; n < N; n++) {
  const src = program();
  const base = path.join(dir, `p${n}`);
  fs.writeFileSync(base + '.ink', src);
  inkBuild(['build', `p${n}.ink`, '--target=c', '-o', `p${n}.c`]);
  const cc = spawnSync(CC[0], [...CC.slice(1), '-O1', '-ffp-contract=off', '-o', base + '_c' + EXE, base + '.c', ...(EXE ? [] : ['-lm', '-pthread'])], { encoding: 'utf8' });
  if (cc.status !== 0) { console.log('C COMPILER FAILED\n' + cc.stderr.split('\n').filter((l) => l.includes('error')).slice(0, 5).join('\n') + '\n' + src); process.exit(1); }
  const want = runExe(base + '_c' + EXE);
  if (want.trap) traps++;
  inkBuild(['build', `p${n}.ink`, '--target=native', '-o', `p${n}_n${EXE}`]);
  const nat = runExe(base + '_n' + EXE);
  inkBuild(['build', `p${n}.ink`, '--target=wasm', '-o', `p${n}.wasm`]);
  const wasm = await runWasm(base + '.wasm');
  const bad = [];
  if (nat.out !== want.out || nat.trap !== want.trap || nat.status !== want.status) bad.push(`native: ${JSON.stringify(nat.out)} trap [${nat.trap}] status ${nat.status}`);
  const wantMsg = want.trap.replace(/^.*?: /, '');
  if (wasm.out !== want.out || (want.trap === '') !== (wasm.trap === '') || !wasm.trap.includes(wantMsg)) bad.push(`wasm:   ${JSON.stringify(wasm.out)} trap [${wasm.trap}]`);
  if (bad.length) {
    failures++;
    console.log(`MISMATCH (program ${n})\n--- C back end: ${JSON.stringify(want.out)} trap [${want.trap}] status ${want.status}\n--- ${bad.join('\n--- ')}\n${src}`);
    if (failures >= 3) break;
  }
}
fs.rmSync(dir, { recursive: true, force: true });
console.log(`loopfuzz2: ${N} programs (${traps} trapping), ${failures} mismatches`);
process.exitCode = failures ? 1 : 0;
