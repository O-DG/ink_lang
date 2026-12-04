// Runs tests/cases on the WebAssembly and JavaScript back ends with the self-hosted
// compiler (build/ink) and the playground host: stdout must equal the `//> ` lines,
// `//< ` lines are stdin, and a `//trap: ` line must be the trap's message.
// Programs the browser host cannot run (threads, sockets, processes, devices, C
// functions: E0402) are skipped, and so are those run.sh skips.
//
//   node tests/web.mjs [name-filter]
import { execFileSync } from 'node:child_process';
import { readFileSync, readdirSync, mkdtempSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { instantiate } from '../playground/host.js';

const root = resolve(import.meta.dirname, '..');
const ink = existsSync(join(root, 'build/ink.exe')) ? join(root, 'build/ink.exe') : join(root, 'build/ink');
const filter = process.argv[2] ?? '';
const skip = new Set(['time.ink', 'modules.ink']);
const tmp = mkdtempSync(join(tmpdir(), 'ink-web-'));
let pass = 0, fail = 0, skipped = 0;

function lines(src, prefix) {
  return src.split(/\r?\n/).filter((l) => l.startsWith(prefix)).map((l) => l.slice(prefix.length));
}

async function runOne(code, stdinText, name) {
  let out = '';
  const input = Buffer.from(stdinText);
  let at = 0;
  const dec = new TextDecoder();
  const opts = {
    args: [name],                       // as on a command line: the program first
    stdout: (b) => { out += dec.decode(b, { stream: true }); },
    stderr: () => {},
    stdin: (buf) => {
      const n = Math.min(buf.length, input.length - at);
      buf.set(input.subarray(at, at + n));
      at += n;
      return n;
    },
  };
  try {
    const inst = await instantiate(code, opts);
    await inst.run();
    return { out, trap: null };
  } catch (e) {
    if (e && e.kind) return { out, trap: e.message };
    return { out, trap: 'host error: ' + (e && e.message) };
  }
}

for (const file of readdirSync(join(root, 'tests/cases')).sort()) {
  if (!file.endsWith('.ink') || !file.includes(filter)) continue;
  if (skip.has(file)) { skipped++; continue; }
  const src = readFileSync(join(root, 'tests/cases', file), 'utf8');
  const want = lines(src, '//> ').join('\n') + (lines(src, '//> ').length ? '\n' : '');
  const stdinText = lines(src, '//< ').map((l) => l + '\n').join('');
  const trapWant = lines(src, '//trap: ')[0];
  for (const target of ['wasm', 'js']) {
    const out = join(tmp, file.replace(/\.ink$/, target === 'wasm' ? '.wasm' : '.mjs'));
    try {
      execFileSync(ink, ['build', file, `--target=${target}`, '-o', out], { cwd: join(root, 'tests/cases'), stdio: 'pipe' });
    } catch (e) {
      const msg = String(e.stderr ?? '') + String(e.stdout ?? '');
      if (msg.includes('E0402')) { skipped++; continue; }
      fail++; console.log(`FAIL ${file} (${target}): build failed\n${msg.split('\n').slice(0, 3).join('\n')}`); continue;
    }
    const code = target === 'wasm' ? readFileSync(out) : (await import(pathToFileURL(out).href)).default;
    const r = await runOne(code, stdinText, file);
    const got = r.out.replace(/\r/g, '');
    let ok;
    if (trapWant !== undefined) ok = got === want && r.trap !== null && r.trap.includes(trapWant);
    else ok = got === want && r.trap === null;
    if (ok) pass++;
    else {
      fail++;
      console.log(`FAIL ${file} (${target})`);
      if (got !== want) console.log(`  stdout: ${JSON.stringify(got.slice(0, 200))}\n  want:   ${JSON.stringify(want.slice(0, 200))}`);
      if (trapWant !== undefined || r.trap) console.log(`  trap: ${r.trap}  want: ${trapWant}`);
    }
  }
}
rmSync(tmp, { recursive: true, force: true });
console.log(`web: ${pass} passed, ${fail} failed, ${skipped} skipped`);
process.exitCode = fail > 0 ? 1 : 0;
