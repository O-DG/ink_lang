// Checks that documentation stays true: every ```ink block in docs/SPEC.md and
// README.md that contains `fn main` must compile, and every example in
// examples/ must compile. Also verifies the "no effects => no imports" claim.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { compile } from '../src/compiler.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
let failures = 0, n = 0;
const checkSrc = (label, src) => {
  n++;
  const res = compile(src);
  if (!res.ok) { failures++; console.log(`FAIL ${label}: ${res.diagnostics.map((d) => `${d.line}:${d.col} ${d.code} ${d.message}`).join('; ')}`); }
  return res;
};

for (const doc of ['docs/SPEC.md', 'README.md']) {
  const file = path.join(root, doc);
  if (!fs.existsSync(file)) continue;
  const text = fs.readFileSync(file, 'utf8');
  let i = 0;
  for (const m of text.matchAll(/```ink\r?\n([\s\S]*?)```/g)) {
    i++;
    if (/\bfn main\b/.test(m[1])) checkSrc(`${doc} block ${i}`, m[1]);
  }
}
for (const f of fs.readdirSync(path.join(root, 'examples'))) {
  if (f.endsWith('.ink')) checkSrc(`examples/${f}`, fs.readFileSync(path.join(root, 'examples', f), 'utf8'));
}
for (const f of ['bench/bench.ink']) checkSrc(f, fs.readFileSync(path.join(root, f), 'utf8'));

// A program with no effects must have an empty import section.
const pure = checkSrc('pure module', 'pub fn square(x: Int) -> Int { return x * x }\npub fn hyp(a: Float, b: Float) -> Float { return sqrt(a * a + b * b) }\n');
if (pure.ok && (pure.imports.length !== 0 || WebAssembly.Module.imports(new WebAssembly.Module(pure.wasm)).length !== 0)) {
  failures++; console.log('FAIL pure module has imports: ' + pure.imports);
}
console.log(`docs: ${n} sources checked, ${failures} failed`);
process.exit(failures ? 1 : 0);
