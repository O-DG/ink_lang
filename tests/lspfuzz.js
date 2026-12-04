// Robustness fuzzer for `ink lsp`: the server parses input from outside, so
// malformed, truncated and hostile messages must never crash or hang it. Every
// run must end with exit status 0 (end of input) and well-framed output.
//
//   node tests/lspfuzz.js /path/to/ink [runs=300] [seed=1]
// (on Windows the path must name a file ending in .exe, e.g. a copy of build/ink)
import { spawnSync } from 'node:child_process';

const ink = process.argv[2];
const N = Number(process.argv[3] ?? 300);
let seed = Number(process.argv[4] ?? 1) >>> 0 || 1;
const rnd = (n) => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed % n; };
const pick = (xs) => xs[rnd(xs.length)];

const SOURCES = ['fn main() uses io {\n  print("hi")\n}\n', 'fn main() {\n  let x: Float = 1\n}\n', 'import "nope.ink" as m\nfn main() { m.f() }\n',
  'fn main() uses io { print("한글 😀" + 1) }', '', '((((((((', 'fn f<T>(x: T) -> T { return x }\nfn main() { let a = f(1) }\n'];
const uri = () => pick(['file:///tmp/a.ink', 'file:///C:/x%20y/b.ink', 'file:///tmp/%zz.ink', 'untitled:1', '', 'file:///' + 'a/'.repeat(rnd(40)) + 'x.ink']);
const VALID = [
  () => ({ jsonrpc: '2.0', id: rnd(100), method: 'initialize', params: { capabilities: {} } }),
  () => ({ jsonrpc: '2.0', method: 'textDocument/didOpen', params: { textDocument: { uri: uri(), text: pick(SOURCES) } } }),
  () => ({ jsonrpc: '2.0', method: 'textDocument/didChange', params: { textDocument: { uri: uri() }, contentChanges: [{ text: pick(SOURCES) }] } }),
  () => ({ jsonrpc: '2.0', method: 'textDocument/didClose', params: { textDocument: { uri: uri() } } }),
  () => ({ jsonrpc: '2.0', method: 'textDocument/didSave', params: { textDocument: { uri: uri() } } }),
  () => ({ jsonrpc: '2.0', id: 'x' + rnd(9), method: pick(['textDocument/hover', 'shutdown', '', '$/cancelRequest']), params: pick([{}, [], null, 5, 'x']) }),
];
const JUNK = ['{', '}', '[', ']', '"', '\\', '\\u12', '\\ud83d', ':', ',', 'null', 'true', '1e999', '-', '\u0000', '\n', '{"a":'.repeat(100), '['.repeat(500), '"' + 'x'.repeat(3000)];

function mutate(text) {
  const r = rnd(8);
  if (r < 3) return text;
  const at = rnd(text.length + 1);
  if (r === 3) return text.slice(0, at);                                   // truncated
  if (r === 4) return text.slice(0, at) + pick(JUNK) + text.slice(at);     // junk inserted
  if (r === 5) return text.slice(0, at) + text.slice(at + 1 + rnd(8));     // bytes removed
  if (r === 6) return pick(JUNK) + pick(JUNK);
  return text.replace(/"text"|"uri"|"method"|"params"/, pick(['"text"', '"x"', '1', '"method"']));
}
function frame(body) {
  const bytes = Buffer.from(body, 'utf8');
  const r = rnd(12);
  let len = String(bytes.length);
  if (r === 0) len = String(bytes.length + rnd(50));          // announces more than it sends
  if (r === 1) len = String(Math.max(0, bytes.length - rnd(5)));
  if (r === 2) len = pick(['-1', 'abc', '', '99999999999999999999', '0']);
  const head = r === 3 ? `Content-Type: x\r\ncontent-length: ${len}\r\n\r\n` : r === 4 ? `Content-Length: ${len}\n\n` : `Content-Length: ${len}\r\n\r\n`;
  return Buffer.concat([Buffer.from(head), bytes]);
}

let failures = 0, replies = 0;
for (let n = 0; n < N; n++) {
  const parts = [];
  for (let i = 0, k = 1 + rnd(8); i < k; i++) parts.push(frame(mutate(JSON.stringify(pick(VALID)()))));
  const input = Buffer.concat(parts);
  const run = spawnSync(ink, ['lsp'], { input, timeout: 20000 });
  let bad = null;
  if (run.error) bad = `did not finish: ${run.error.code}`;
  else if (run.status !== 0) bad = `exit status ${run.status}: ${run.stderr.toString().slice(0, 200)}`;
  else {
    // the output must be a sequence of well-framed JSON messages
    let out = run.stdout, p = 0;
    while (p < out.length && !bad) {
      const m = /^Content-Length: (\d+)\r\n\r\n/.exec(out.subarray(p, p + 40).toString('latin1'));
      if (!m) { bad = 'badly framed output'; break; }
      const body = out.subarray(p + m[0].length, p + m[0].length + Number(m[1]));
      try { JSON.parse(body.toString('utf8')); replies++; } catch { bad = 'reply is not JSON: ' + body.toString('utf8').slice(0, 120); }
      p += m[0].length + Number(m[1]);
    }
  }
  if (bad) {
    failures++;
    console.log(`FAIL (run ${n}): ${bad}\n--- input\n${input.toString('utf8').slice(0, 1500)}\n---`);
    if (failures >= 3) break;
  }
}
console.log(`lspfuzz: ${N} sessions, ${replies} replies, ${failures} failures`);
process.exit(failures ? 1 : 0);
