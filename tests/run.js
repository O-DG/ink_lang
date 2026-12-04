// Ink test runner.
//   tests/cases/*.ink   programs; expected stdout is given by `//> ` lines,
//                       an expected runtime trap by a `//trap: message` line.
//   tests/errors/*.ink  programs that must fail to compile; expected error
//                       codes are given by `//! E0000` lines (in order).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';
import { instantiate, InkTrap } from '../src/host.js';

const root = path.dirname(fileURLToPath(import.meta.url));
const filter = process.argv[2];
let pass = 0, fail = 0;
const bad = (file, msg) => { fail++; console.log(`FAIL ${file}\n     ${msg.replace(/\n/g, '\n     ')}`); };

function runProgram(wasm, stdin = '') {
  const chunks = [];
  let input = new TextEncoder().encode(stdin);
  const files = new Map(); // in-memory file system for the 'fs' capability
  const inst = instantiate(wasm, {
    args: ['prog', 'alpha', 'beta'],
    random: (buf) => buf.fill(7),
    fs: {
      open(path, mode) {
        if (mode === 'w') { const f = { data: [], pos: 0 }; files.set(path, f); return f; }
        const f = files.get(path);
        return f ? { data: f.data, pos: 0 } : 44;
      },
      read(h, buf) { const n = Math.min(buf.length, h.data.length - h.pos, 5); buf.set(h.data.slice(h.pos, h.pos + n)); h.pos += n; return n; },
      write(h, bytes) { const n = Math.min(bytes.length, 7); h.data.push(...bytes.subarray(0, n)); return n; },
      close() {},
    },
    stdout: (b) => chunks.push(b),
    stderr: (b) => chunks.push(b),
    stdin: (buf) => { const n = Math.min(buf.length, input.length, 7); buf.set(input.subarray(0, n)); input = input.subarray(n); return n; },
    now: () => 123456789n,
  });
  let trap = null;
  try { inst.run(); } catch (e) { if (e instanceof InkTrap) trap = e.message; else throw e; }
  return { out: new TextDecoder().decode(Buffer.concat(chunks)), trap };
}

for (const file of fs.readdirSync(path.join(root, 'cases')).sort()) {
  if (!file.endsWith('.ink') || (filter && !file.includes(filter))) continue;
  const src = fs.readFileSync(path.join(root, 'cases', file), 'utf8');
  const lines = src.split(/\r?\n/);
  const expected = lines.filter((l) => l.startsWith('//>')).map((l) => l.slice(4)).join('\n');
  const expTrap = lines.find((l) => l.startsWith('//trap: '))?.slice(8) ?? null;
  const stdin = lines.filter((l) => l.startsWith('//< ')).map((l) => l.slice(4) + '\n').join('');
  try {
    const res = compile(src, { file, readFile: (p) => { try { return fs.readFileSync(path.join(root, 'cases', p), 'utf8'); } catch { return null; } } });
    if (!res.ok) { bad(file, 'compile error: ' + res.diagnostics.map((d) => `${d.line}:${d.col} ${d.code} ${d.message}`).join('\n')); continue; }
    // Every program runs on both back ends and must behave identically.
    const resJs = compile(src, { file, target: 'js', readFile: (p) => { try { return fs.readFileSync(path.join(root, 'cases', p), 'utf8'); } catch { return null; } } });
    let failed = false;
    for (const [backend, code] of [['wasm', res.wasm], ['js', resJs.load()]]) {
      const { out, trap } = runProgram(code, stdin);
      const got = out.replace(/\n$/, '');
      if (got !== expected) { bad(`${file} [${backend}]`, `stdout mismatch\n--- expected\n${expected}\n--- got\n${got}`); failed = true; break; }
      if (trap !== expTrap) { bad(`${file} [${backend}]`, `trap mismatch: expected ${expTrap}, got ${trap}`); failed = true; break; }
    }
    if (!failed) pass++;
  } catch (e) { bad(file, 'crash: ' + (e.stack || e)); }
}

for (const file of fs.readdirSync(path.join(root, 'errors')).sort()) {
  if (!file.endsWith('.ink') || (filter && !file.includes(filter))) continue;
  const src = fs.readFileSync(path.join(root, 'errors', file), 'utf8');
  const want = src.split(/\r?\n/).filter((l) => l.startsWith('//! ')).map((l) => l.slice(4).trim());
  try {
    const res = compile(src, { file, readFile: (p) => { try { return fs.readFileSync(path.join(root, 'errors', p), 'utf8'); } catch { return null; } } });
    const got = res.diagnostics.map((d) => `${d.code}@${d.line}`);
    if (res.ok) { bad(file, 'expected compile errors, but compilation succeeded'); continue; }
    if (got.join(' ') !== want.join(' ')) { bad(file, `expected ${want.join(' ')}\n     got      ${got.join(' ')}\n${res.diagnostics.map((d) => `${d.line}:${d.col} ${d.code} ${d.message}${d.hint ? '\n   hint: ' + d.hint : ''}`).join('\n')}`); continue; }
    pass++;
  } catch (e) { bad(file, 'crash: ' + (e.stack || e)); }
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
