// Calls the `pub` functions of a WebAssembly library from JavaScript, exchanging
// strings and arrays through the exported ink_* helpers (reference, section 15).
//
//   ink build tests/wasm_host/lib.ink --target=wasm -o lib.wasm
//   ink build tests/wasm_host/lib.ink --target=js -o lib.mjs
//   node tests/wasm_host/run.mjs lib.wasm lib.mjs        exit status 0 = ok
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

let failed = 0;
function check(name, got, want) {
  const a = JSON.stringify(got, (k, v) => (typeof v === 'bigint' ? v.toString() + 'n' : v));
  const b = JSON.stringify(want, (k, v) => (typeof v === 'bigint' ? v.toString() + 'n' : v));
  if (a !== b) { failed++; console.log(`FAIL ${name}: got ${a}, want ${b}`); }
}

// ---- WebAssembly build
const x = (await WebAssembly.instantiate(fs.readFileSync(process.argv[2]), {})).instance.exports;
function toInk(text) {
  const b = new TextEncoder().encode(text), s = x.ink_str_new(BigInt(b.length));
  b.forEach((v, i) => x.ink_str_set(s, BigInt(i), BigInt(v)));
  return s;
}
function fromInk(s) {
  const b = new Uint8Array(Number(x.ink_str_len(s)));
  for (let i = 0; i < b.length; i++) b[i] = Number(x.ink_str_get(s, BigInt(i)));
  return new TextDecoder().decode(b);
}
check('wasm shout', fromInk(x.shout(toInk('hi 한글'))), 'HI 한글!');
const ev = x.evens(7n), evs = [];
for (let i = 0n; i < x.ink_ints_len(ev); i++) evs.push(x.ink_ints_get(ev, i));
check('wasm evens', evs, [0n, 2n, 4n, 6n]);
const ints = x.ink_ints_new();
[4n, 5n, -6n].forEach((v) => x.ink_ints_push(ints, v));
check('wasm total', x.total(ints), 3n);
const fl = x.ink_floats_new();
[1.5, 2.5].forEach((v) => x.ink_floats_push(fl, v));
check('wasm mean', x.mean(fl), 2);
check('wasm floats', [x.ink_floats_len(fl), x.ink_floats_get(fl, 1n)], [2n, 2.5]);
const ws = x.ink_strs_new();
['a', 'longest', 'bb'].forEach((w) => x.ink_strs_push(ws, toInk(w)));
check('wasm longest', fromInk(x.longest(ws)), 'longest');
const parts = x.words(toInk('one two'));
check('wasm words', [x.ink_strs_len(parts), fromInk(x.ink_strs_get(parts, 1n))], [2n, 'two']);
let trapped = false;
try { x.ink_str_set(toInk('a'), 5n, 65n); } catch (e) { trapped = true; }
check('wasm str_set out of range traps', trapped, true);

// ---- JavaScript build: values are converted at the boundary
if (process.argv[3]) {
  const lib = (await import(pathToFileURL(process.argv[3]).href)).default({});
  const dec = (b) => new TextDecoder().decode(b);
  check('js shout', dec(lib.shout('hi 한글')), 'HI 한글!');
  check('js evens', lib.evens(7n), [0n, 2n, 4n, 6n]);
  check('js total bigint', lib.total([4n, 5n, -6n]), 3n);
  check('js total number', lib.total([4, 5, -6]), 3n);
  check('js mean', lib.mean([1.5, 2.5]), 2);
  check('js longest', dec(lib.longest(['a', 'longest', 'bb'])), 'longest');
  check('js words', lib.words('one two').map(dec), ['one', 'two']);
  let threw = false;
  try { lib.shout(42); } catch (e) { threw = e instanceof TypeError; }
  check('js wrong Str argument is a TypeError', threw, true);
}

console.log(failed === 0 ? 'wasm_host: ok' : `wasm_host: ${failed} failed`);
process.exit(failed === 0 ? 0 : 1);
