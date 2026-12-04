// Differential fuzzer for Ink integer semantics.
//
// Generates random functions made of checked/wrapping arithmetic, loops and
// immutable bindings, compiles them, and compares every result (value or trap
// kind) with a BigInt reference interpreter. This exercises the optimizer:
// interval analysis, sign-based overflow checks and loop-invariant hoisting
// must never change what a program computes or whether/where it traps.
//
//   node tests/fuzz.js [programs=400] [seed=1]
//
// With the environment variable INK_CC set to a C compiler command (for example
// INK_CC="zig cc"), every batch is also compiled through the C back end into a
// native executable whose results must match as well.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { compile } from '../src/compiler.js';
import { instantiate, InkTrap } from '../src/host.js';
import { selfDiff } from './selfhost.js';

const CC = process.env.INK_CC ? process.env.INK_CC.split(' ').filter(Boolean) : null;
const tmpDir = CC ? fs.mkdtempSync(path.join(os.tmpdir(), 'ink-fuzz-')) : null;
let nativeChecked = 0;

const N = Number(process.argv[2] ?? 400);
let seed = BigInt(process.argv[3] ?? 1);
const MASK = (1n << 64n) - 1n, MIN = -(1n << 63n), MAX = (1n << 63n) - 1n;
function rnd(n) { // xorshift64*
  seed ^= seed >> 12n; seed ^= (seed << 25n) & MASK; seed ^= seed >> 27n;
  return Number(((seed * 2685821657736338717n) & MASK) >> 33n) % n;
}
const pick = (a) => a[rnd(a.length)];
const wrap = (v) => BigInt.asIntN(64, v);

const EDGE = [0n, 1n, -1n, 2n, 3n, 7n, 10n, 63n, 64n, 255n, 1000n, 65536n, 2147483647n, 2147483648n, -2147483648n,
  3037000499n, 3037000500n, 4294967296n, MAX, MAX - 1n, MIN, MIN + 1n, 1n << 62n, -(1n << 62n)];
const BIN = ['+', '+', '+', '-', '-', '*', '*', '/', '%', '+%', '-%', '*%', '&', '|', '^', '<<', '>>'];

class Trap extends Error { constructor(kind) { super(kind); this.kind = kind; } }

// expression AST: {k:'lit',v} | {k:'var',name} | {k:'bin',op,l,r} | {k:'neg',e}
function genExpr(vars, depth) {
  const r = rnd(10);
  if (depth <= 0 || r < 3) {
    if (rnd(3) === 0 || !vars.length) return { k: 'lit', v: rnd(4) === 0 ? pick(EDGE) : BigInt(rnd(20) - 4) };
    return { k: 'var', name: pick(vars) };
  }
  if (r === 3) return { k: 'neg', e: genExpr(vars, depth - 1) };
  if (r === 4) { // range-narrowing shapes that the optimizer reasons about
    const e = genExpr(vars, depth - 1);
    return pick([
      { k: 'bin', op: '&', l: e, r: { k: 'lit', v: pick([1n, 7n, 255n, 65535n, 0x7fffffffn]) } },
      { k: 'bin', op: '%', l: e, r: { k: 'lit', v: pick([2n, 3n, 10n, 1000n, -7n]) } },
      { k: 'bin', op: '>>', l: e, r: { k: 'lit', v: pick([1n, 8n, 32n, 40n, 62n]) } },
      { k: 'bin', op: '/', l: e, r: { k: 'lit', v: pick([2n, 3n, 1000n, 4294967296n]) } },
    ]);
  }
  return { k: 'bin', op: pick(BIN), l: genExpr(vars, depth - 1), r: genExpr(vars, depth - 1) };
}
function show(e) {
  if (e.k === 'lit') return e.v < 0n ? (e.v === MIN ? '(-9223372036854775807 - 1)' : `(${e.v})`) : String(e.v);
  if (e.k === 'var') return e.name;
  if (e.k === 'neg') return `(-${show(e.e)})`;
  return `(${show(e.l)} ${e.op} ${show(e.r)})`;
}
const chk = (v) => { if (v < MIN || v > MAX) throw new Trap('integer overflow'); return v; };
function evalExpr(e, env) {
  if (e.k === 'lit') return e.v;
  if (e.k === 'var') return env[e.name];
  if (e.k === 'neg') return chk(-evalExpr(e.e, env));
  const a = evalExpr(e.l, env), b = evalExpr(e.r, env);
  switch (e.op) {
    case '+': return chk(a + b);
    case '-': return chk(a - b);
    case '*': return chk(a * b);
    case '/': if (b === 0n) throw new Trap('division by zero'); return chk(a / b);
    case '%': if (b === 0n) throw new Trap('division by zero'); return a % b;
    case '+%': return wrap(a + b);
    case '-%': return wrap(a - b);
    case '*%': return wrap(a * b);
    case '&': return a & b;
    case '|': return a | b;
    case '^': return a ^ b;
    case '<<': if (b < 0n || b > 63n) throw new Trap('shift amount out of range (must be 0..63)'); return wrap(a << b);
    case '>>': if (b < 0n || b > 63n) throw new Trap('shift amount out of range (must be 0..63)'); return a >> b;
  }
  throw new Error('op ' + e.op);
}

// statement AST
function genBlock(vars, mutable, depth, fresh) {
  const stmts = [];
  const n = 1 + rnd(3);
  vars = [...vars];
  for (let i = 0; i < n; i++) {
    const r = rnd(10);
    if (r < 3) {
      const name = fresh();
      stmts.push({ k: 'let', name, e: genExpr(vars, 3) });
      vars.push(name);
    } else if (r < 6) {
      stmts.push({ k: 'acc', target: pick(mutable), op: pick(['+%', '^', '-%']), e: genExpr(vars, 3) });
    } else if (r < 7 && mutable.length) {
      stmts.push({ k: 'set', target: pick(mutable), op: pick(['=', '+=', '-=', '*=']), e: genExpr(vars, 2) });
    } else if (r < 9 && depth > 0) {
      const name = fresh();
      const from = rnd(3) === 0 ? genExpr(vars, 1) : { k: 'lit', v: BigInt(rnd(3)) };
      const count = { k: 'lit', v: BigInt(rnd(4)) };
      stmts.push({ k: 'for', name, from, count, body: genBlock([...vars, name], mutable, depth - 1, fresh) });
    } else if (depth > 0) {
      const name = fresh();
      stmts.push({ k: 'while', name, count: BigInt(rnd(4)), body: genBlock([...vars, name], mutable, depth - 1, fresh) });
    } else {
      stmts.push({ k: 'acc', target: pick(mutable), op: '+%', e: genExpr(vars, 2) });
    }
  }
  return stmts;
}
function showBlock(stmts, ind) {
  let out = '';
  for (const s of stmts) {
    if (s.k === 'let') out += `${ind}let ${s.name} = ${show(s.e)}\n`;
    else if (s.k === 'acc') out += `${ind}${s.target} = ${s.target} ${s.op} ${show(s.e)}\n`;
    else if (s.k === 'set') out += `${ind}${s.target} ${s.op} ${show(s.e)}\n`;
    else if (s.k === 'for') {
      // the upper bound uses wrapping addition so that the bound itself never traps
      out += `${ind}let ${s.name}_lo = ${show(s.from)}\n${ind}for ${s.name} in ${s.name}_lo..${s.name}_lo +% ${s.count.v} {\n${showBlock(s.body, ind + '  ')}${ind}}\n`;
    } else {
      out += `${ind}var ${s.name} = 0\n${ind}while ${s.name} < ${s.count} {\n${showBlock(s.body, ind + '  ')}${ind}  ${s.name} += 1\n${ind}}\n`;
    }
  }
  return out;
}
function run(stmts, env) {
  for (const s of stmts) {
    if (s.k === 'let') env[s.name] = evalExpr(s.e, env);
    else if (s.k === 'acc') {
      const v = evalExpr(s.e, env), t = env[s.target];
      env[s.target] = s.op === '+%' ? wrap(t + v) : s.op === '-%' ? wrap(t - v) : t ^ v;
    } else if (s.k === 'set') {
      const t = env[s.target]; // the target is read before the right-hand side is evaluated
      const v = evalExpr(s.e, env);
      env[s.target] = s.op === '=' ? v : chk(s.op === '+=' ? t + v : s.op === '-=' ? t - v : t * v);
    } else if (s.k === 'for') {
      const lo = evalExpr(s.from, env);
      const hi = wrap(lo + s.count.v);
      for (let i = lo; i < hi; i++) { env[s.name] = i; run(s.body, env); }
    } else {
      env[s.name] = 0n;
      while (env[s.name] < s.count) { run(s.body, env); env[s.name] = chk(env[s.name] + 1n); }
    }
  }
}

let checked = 0, traps = 0, failures = 0;
const BATCH = 40;
for (let base = 0; base < N; base += BATCH) {
  const base0 = base;
  const progs = [];
  let src = '';
  for (let p = 0; p < Math.min(BATCH, N - base); p++) {
    let id = 0;
    const fresh = () => `v${id++}`;
    const body = genBlock(['a', 'b', 'c', 'x', 'y'], ['x', 'y'], 2, fresh);
    const ret = genExpr(['a', 'b', 'c', 'x', 'y'], 2);
    const name = `f${base + p}`;
    const text = `pub fn ${name}(a: Int, b: Int, c: Int) -> Int {\n  var x = 0\n  var y = 1\n${showBlock(body, '  ')}  return x ^ y ^ ${show(ret)}\n}\n`;
    progs.push({ name, body, ret, text });
    src += text;
  }
  const res = compile(src);
  if (!res.ok) { console.log('COMPILE ERROR', res.diagnostics[0], '\n', src.split('\n').slice(res.diagnostics[0].line - 3, res.diagnostics[0].line + 1).join('\n')); process.exit(1); }
  { // the compiler written in Ink must emit exactly the same module
    const d = selfDiff(src, res, compile(src, { target: 'js' }));
    if (d) { console.log('SELF-HOSTED MISMATCH:', d); console.log(src); process.exit(1); }
  }
  const inst = instantiate(res.wasm);
  const instJs = instantiate(compile(src, { target: 'js' }).load()); // the JavaScript back end must agree too
  const calls = []; // every execution of this batch, replayed natively below
  for (const prog of progs) {
    for (let t = 0; t < 12; t++) {
      const args = [0, 1, 2].map(() => (rnd(2) ? pick(EDGE) : BigInt(rnd(200) - 50)));
      let want;
      try {
        const env = { a: args[0], b: args[1], c: args[2], x: 0n, y: 1n };
        run(prog.body, env);
        want = String(env.x ^ env.y ^ evalExpr(prog.ret, env));
      } catch (e) { if (!(e instanceof Trap)) throw e; want = 'trap: ' + e.kind; }
      let got;
      try { got = String(inst.call(prog.name, ...args)); } catch (e) { if (!(e instanceof InkTrap)) throw e; got = 'trap: ' + e.kind; }
      let gotJs;
      try { gotJs = String(instJs.call(prog.name, ...args)); } catch (e) { if (!(e instanceof InkTrap)) throw e; gotJs = 'trap: ' + e.kind; }
      if (gotJs !== want) got = `${got} (js back end: ${gotJs})`;
      checked++;
      calls.push({ name: prog.name, args, want });
      if (want.startsWith('trap')) traps++;
      if (got !== want) {
        failures++;
        if (failures <= 3) console.log(`MISMATCH ${prog.name}(${args.join(', ')})\n  expected ${want}\n  got      ${got}\n${prog.text}`);
      }
    }
  }
  if (CC) {
    // One native program per batch: print every result that is expected to
    // succeed, then make one call that is expected to trap (if there is one).
    const lit = (v) => (v === MIN ? '(-9223372036854775807 - 1)' : v < 0n ? `(${v})` : String(v));
    const callText = (c) => `print(Str(${c.name}(${c.args.map(lit).join(', ')})))`;
    const good = calls.filter((c) => !c.want.startsWith('trap'));
    const bad = calls.find((c) => c.want.startsWith('trap'));
    const main = `fn main() uses io {\n${good.map((c) => '  ' + callText(c)).join('\n')}\n${bad ? '  ' + callText(bad) + '\n' : ''}}\n`;
    const cres = compile(src + main, { target: 'c' });
    if (!cres.ok) { console.log('NATIVE COMPILE ERROR', cres.diagnostics[0]); process.exit(1); }
    const base = path.join(tmpDir, `b${base0}`);
    fs.writeFileSync(base + '.c', cres.c);
    const exe = base + (process.platform === 'win32' ? '.exe' : '');
    const build = spawnSync(CC[0], [...CC.slice(1), '-O1', '-o', exe, base + '.c', ...(process.platform === 'win32' ? [] : ['-lm'])], { encoding: 'utf8' });
    if (build.status !== 0) { console.log('C COMPILER FAILED\n' + build.stderr.slice(0, 2000)); process.exit(1); }
    const r = spawnSync(exe, [], { encoding: 'utf8', maxBuffer: 1 << 26 });
    const lines = r.stdout.replace(/\r\n/g, '\n').split('\n');
    good.forEach((c, i) => {
      nativeChecked++;
      if (lines[i] !== c.want) { failures++; if (failures <= 3) console.log(`NATIVE MISMATCH ${c.name}(${c.args.join(', ')}): expected ${c.want}, got ${lines[i]}`); }
    });
    if (bad) {
      nativeChecked++;
      if (r.status !== 3 || !r.stderr.includes('runtime error: ' + bad.want.slice(6))) { failures++; if (failures <= 3) console.log(`NATIVE MISMATCH ${bad.name}(${bad.args.join(', ')}): expected ${bad.want}, got status ${r.status} ${r.stderr.slice(0, 200)}`); }
    } else if (r.status !== 0) { failures++; console.log(`NATIVE: unexpected exit status ${r.status}: ${r.stderr.slice(0, 200)}`); }
  }
}
if (tmpDir) fs.rmSync(tmpDir, { recursive: true, force: true });
console.log(`fuzz: ${N} programs, ${checked} executions (${traps} expected traps)${CC ? `, ${nativeChecked} also run natively` : ''}, ${failures} mismatches`);
process.exit(failures ? 1 : 0);
