// Runs the compiled test programs on a standalone WebAssembly engine (wasmtime),
// with no JavaScript host at all: the module talks to wasmtime's own WASI.
//
//   node tests/wasmtime.js <path-to-wasmtime> [filter]
//
// For every tests/cases/*.ink the standard output must match the `//> ` lines,
// and a program that is expected to trap must exit with an error.
// Skipped: programs whose expected output depends on the test harness's fixed
// clock, random source or in-memory file system (time.ink, modules.ink).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';

const wasmtime = process.argv[2];
const filter = process.argv[3];
if (!wasmtime) { console.error('usage: node tests/wasmtime.js <path-to-wasmtime> [filter]'); process.exit(2); }
const root = path.dirname(fileURLToPath(import.meta.url));
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ink-wasmtime-'));
const SKIP = new Set(['time.ink', 'modules.ink']);
const FLAGS = ['run', '-W', 'gc=y', '-W', 'function-references=y'];
let pass = 0, fail = 0, skipped = 0;

for (const file of fs.readdirSync(path.join(root, 'cases')).sort()) {
  if (!file.endsWith('.ink') || (filter && !file.includes(filter))) continue;
  if (SKIP.has(file)) { skipped++; continue; }
  const src = fs.readFileSync(path.join(root, 'cases', file), 'utf8');
  const lines = src.split(/\r?\n/);
  const expected = lines.filter((l) => l.startsWith('//>')).map((l) => l.slice(4)).join('\n');
  const expTrap = lines.some((l) => l.startsWith('//trap: '));
  const stdin = lines.filter((l) => l.startsWith('//< ')).map((l) => l.slice(4) + '\n').join('');
  const res = compile(src, { file, readFile: (p) => { try { return fs.readFileSync(path.join(root, 'cases', p), 'utf8'); } catch { return null; } } });
  if (!res.ok) { fail++; console.log(`FAIL ${file}: does not compile`); continue; }
  const wasmFile = path.join(tmp, file.replace(/\.ink$/, '.wasm'));
  fs.writeFileSync(wasmFile, res.wasm);
  const r = spawnSync(wasmtime, [...FLAGS, wasmFile], { input: stdin, encoding: 'utf8', timeout: 120000 });
  const got = (r.stdout ?? '').replace(/\r\n/g, '\n').replace(/\n$/, '');
  const trapped = r.status !== 0;
  if (got !== expected) { fail++; console.log(`FAIL ${file}: stdout mismatch\n--- expected\n${expected}\n--- got\n${got}\n--- stderr\n${(r.stderr ?? '').slice(0, 600)}`); continue; }
  if (trapped !== expTrap) { fail++; console.log(`FAIL ${file}: expected ${expTrap ? 'a trap' : 'success'}, exit status ${r.status}\n${(r.stderr ?? '').slice(0, 600)}`); continue; }
  pass++;
}
fs.rmSync(tmp, { recursive: true, force: true });
console.log(`\nwasmtime: ${pass} passed, ${fail} failed, ${skipped} skipped (harness-specific)`);
process.exit(fail ? 1 : 0);
