// Runs bench/bench.ink (compiled to WebAssembly) and the JavaScript reference
// implementations, and prints a comparison table.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';
import { instantiate } from '../src/host.js';
import { benchmarks } from './bench.js';

const dir = path.dirname(fileURLToPath(import.meta.url));
const src = fs.readFileSync(path.join(dir, 'bench.ink'), 'utf8');

const t0 = performance.now();
const res = compile(src);
const compileMs = performance.now() - t0;
if (!res.ok) { console.error(res.diagnostics); process.exit(1); }

function runInk() {
  let out = '';
  instantiate(res.wasm, { stdout: (b) => { out += new TextDecoder().decode(b); }, now: () => process.hrtime.bigint() }).run();
  return out.trim().split('\n').map((l) => { const [name, result, ms] = l.split(' '); return { name, result, ms: Number(ms) }; });
}

// Best of 3 runs for each side.
const ink = runInk();
for (let i = 0; i < 2; i++) runInk().forEach((r, k) => { ink[k].ms = Math.min(ink[k].ms, r.ms); });
const js = benchmarks.map(([name, fn]) => {
  let best = Infinity, result;
  for (let i = 0; i < 3; i++) { const t = performance.now(); result = fn(); best = Math.min(best, performance.now() - t); }
  return { name, result: String(result), ms: Math.round(best) };
});

console.log(`compile: ${compileMs.toFixed(1)} ms, module size: ${res.wasm.length} bytes, node ${process.version}\n`);
console.log('benchmark        Ink (ms)   JS (ms)   Ink/JS   result');
console.log('---------------  --------  --------  -------  ------');
ink.forEach((r, i) => {
  const j = js[i];
  const same = Number(r.result) === Number(j.result) || Math.abs(Number(r.result) - Number(j.result)) < 1e-6 * Math.abs(Number(j.result));
  console.log(`${r.name.padEnd(15)}  ${String(r.ms).padStart(8)}  ${String(j.ms).padStart(8)}  ${(r.ms / Math.max(j.ms, 1)).toFixed(2).padStart(7)}  ${r.result}${same ? '' : `  (JS: ${j.result}) MISMATCH`}`);
});
