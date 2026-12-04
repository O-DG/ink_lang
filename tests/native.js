// Runs the test programs as native executables through the C back end.
//
//   node tests/native.js <c-compiler> [compiler args...] [--filter=name] [--keep] [--ink=path]
//   e.g. node tests/native.js zig cc        node tests/native.js gcc
//
// With --ink=<path to a self-hosted ink executable> the programs are compiled to
// C by that compiler (written in Ink) instead of the JavaScript one.
//
// Every tests/cases/*.ink is compiled to C, built with the given C compiler and
// executed. Standard output must match the `//> ` lines and a `//trap: ` line
// must appear in the program's error output (with exit status 3).
// Skipped: programs whose expected output depends on the test harness's fixed
// clock, random source or in-memory file system (time.ink, modules.ink).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';

const argv = process.argv.slice(2);
const filter = argv.find((a) => a.startsWith('--filter='))?.slice(9);
const keep = argv.includes('--keep');
const inkExe = argv.find((a) => a.startsWith('--ink='))?.slice(6);
const cc = argv.filter((a) => !a.startsWith('--'));
if (!cc.length) { console.error('usage: node tests/native.js <c-compiler> [args...] [--filter=name]'); process.exit(2); }
const root = path.dirname(fileURLToPath(import.meta.url));
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ink-native-'));
const SKIP = new Set(['time.ink', 'modules.ink']);
const exeSuffix = process.platform === 'win32' ? '.exe' : '';

function run(cmd, args, input, cwd) {
  return new Promise((resolve) => {
    const p = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], cwd });
    const out = [], err = [];
    p.stdout.on('data', (d) => out.push(d));
    p.stderr.on('data', (d) => err.push(d));
    p.on('error', (e) => resolve({ status: -1, stdout: '', stderr: String(e) }));
    p.on('close', (status) => resolve({ status, stdout: Buffer.concat(out).toString('utf8'), stderr: Buffer.concat(err).toString('utf8') }));
    p.stdin.on('error', () => {});
    p.stdin.end(input ?? '');
  });
}

const cases = fs.readdirSync(path.join(root, 'cases')).filter((f) => f.endsWith('.ink') && (!filter || f.includes(filter))).sort();
let pass = 0, fail = 0, skipped = 0;
const failed = (file, msg) => { fail++; console.log(`FAIL ${file}: ${msg}`); };

async function one(file) {
  if (SKIP.has(file)) { skipped++; return; }
  const src = fs.readFileSync(path.join(root, 'cases', file), 'utf8');
  const lines = src.split(/\r?\n/);
  const expected = lines.filter((l) => l.startsWith('//>')).map((l) => l.slice(4)).join('\n');
  const expTrap = lines.find((l) => l.startsWith('//trap: '))?.slice(8) ?? null;
  const stdin = lines.filter((l) => l.startsWith('//< ')).map((l) => l.slice(4) + '\n').join('');
  const base = path.join(tmp, file.replace(/\.ink$/, ''));
  if (inkExe) {
    const made = await run(path.resolve(inkExe), ['build', file, '-o', base + '.c'], '', path.join(root, 'cases'));
    if (made.status !== 0) return failed(file, 'ink build failed: ' + (made.stderr || made.stdout).slice(0, 600));
  } else {
    const res = compile(src, { file, target: 'c', readFile: (p) => { try { return fs.readFileSync(path.join(root, 'cases', p), 'utf8'); } catch { return null; } } });
    if (!res.ok) return failed(file, 'does not compile: ' + JSON.stringify(res.diagnostics[0]));
    fs.writeFileSync(base + '.c', res.c);
  }
  const build = await run(cc[0], [...cc.slice(1), '-O1', '-o', base + exeSuffix, base + '.c', ...(process.platform === 'win32' ? [] : ['-lm'])]);
  if (build.status !== 0) return failed(file, 'C compiler failed:\n' + build.stderr.split('\n').filter((l) => /error/.test(l)).slice(0, 8).join('\n'));
  const r = await run(base + exeSuffix, [], stdin);
  const got = r.stdout.replace(/\r\n/g, '\n').replace(/\n$/, '');
  if (got !== expected) return failed(file, `stdout mismatch\n--- expected\n${expected}\n--- got\n${got}\n--- stderr\n${r.stderr.slice(0, 400)}`);
  if (expTrap === null) { if (r.status !== 0) return failed(file, `exit status ${r.status}: ${r.stderr.slice(0, 300)}`); }
  else if (r.status !== 3 || !r.stderr.includes('runtime error: ' + expTrap)) return failed(file, `expected trap "${expTrap}", got status ${r.status}: ${r.stderr.slice(0, 300)}`);
  pass++;
}

// Build and run a few programs at a time.
const queue = [...cases];
await Promise.all(Array.from({ length: Math.min(4, os.cpus().length) }, async () => { while (queue.length) await one(queue.shift()); }));
if (!keep) fs.rmSync(tmp, { recursive: true, force: true }); else console.log('kept: ' + tmp);
console.log(`\nnative: ${pass} passed, ${fail} failed, ${skipped} skipped (harness-specific)`);
process.exit(fail ? 1 : 0);
