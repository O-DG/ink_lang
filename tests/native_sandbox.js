// Checks the file sandbox and host behaviour of native executables (C back end).
//
//   node tests/native_sandbox.js <c-compiler> [compiler args...]
//
// A probe program is run inside a scratch directory; every attempt to reach
// something outside it (parent paths, absolute paths, device names, a junction
// or symbolic link pointing outside) must fail, while ordinary files — including
// non-ASCII names — must work.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { compile } from '../src/compiler.js';

const cc = process.argv.slice(2);
if (!cc.length) { console.error('usage: node tests/native_sandbox.js <c-compiler> [args...]'); process.exit(2); }

const PROBE = `
fn main() uses io, fs, env {
  let a = args()
  if len(a) < 3 { panic("usage: probe (r|w) path") }
  if a[1] == "w" {
    match write_file(a[2], "written by probe") {
      ok(_) { print("WRITE-OK") }
      err(e) { print("ERR " + e) }
    }
  } else {
    match read_file(a[2]) {
      ok(s) { print("READ-OK " + Str(len(s)) + " " + substr(s, 0, min(len(s), 20))) }
      err(e) { print("ERR " + e) }
    }
  }
}
`;

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ink-sandbox-'));
const root = path.join(tmp, 'root'), outside = path.join(tmp, 'outside');
fs.mkdirSync(path.join(root, 'sub'), { recursive: true });
fs.mkdirSync(outside);
fs.writeFileSync(path.join(outside, 'secret.txt'), 'TOP-SECRET');
fs.writeFileSync(path.join(root, 'inside.txt'), 'inside');
let haveLink = false;
try { fs.symlinkSync(outside, path.join(root, 'link'), 'junction'); haveLink = true; } catch { /* links may need privileges */ }
let haveFileLink = false;
try { fs.symlinkSync(path.join(outside, 'secret.txt'), path.join(root, 'filelink'), 'file'); haveFileLink = true; } catch { /* ignore */ }

const res = compile(PROBE, { target: 'c' });
if (!res.ok) { console.error(res.diagnostics); process.exit(1); }
fs.writeFileSync(path.join(tmp, 'probe.c'), res.c);
const exe = path.join(tmp, 'probe' + (process.platform === 'win32' ? '.exe' : ''));
const build = spawnSync(cc[0], [...cc.slice(1), '-O1', '-o', exe, path.join(tmp, 'probe.c'), ...(process.platform === 'win32' ? [] : ['-lm'])], { encoding: 'utf8' });
if (build.status !== 0) { console.error('C compiler failed\n' + build.stderr.slice(0, 2000)); process.exit(1); }

let pass = 0, fail = 0;
function probe(mode, p, expect) {
  const r = spawnSync(exe, [mode, p], { cwd: root, encoding: 'utf8', timeout: 8000 });
  const out = r.error ? `TIMEOUT/ERROR ${r.error.code}` : r.stdout.trim();
  const ok = expect === 'blocked' ? out.startsWith('ERR ') : out.startsWith(expect);
  if (ok) pass++; else { fail++; console.log(`FAIL ${mode} ${JSON.stringify(p)}: expected ${expect}, got ${out}`); }
}

const blocked = ['../outside/secret.txt', '..', 'sub/../../outside/secret.txt', '/etc/passwd', path.join(outside, 'secret.txt'),
  'C:/Windows/win.ini', '\\\\localhost\\C$\\Windows\\win.ini', '..\\outside\\secret.txt', 'sub'];
if (process.platform === 'win32') blocked.push('NUL', 'nul', 'sub/NUL', 'NUL.txt', 'CON', 'CONOUT$', 'CONIN$', 'AUX', 'PRN', 'COM1', 'LPT1', 'inside.txt::$DATA');
if (haveLink) blocked.push('link/secret.txt');
if (haveFileLink) blocked.push('filelink');
for (const p of blocked) probe('r', p, 'blocked');
for (const p of blocked.filter((x) => x !== 'sub')) probe('w', p, 'blocked');
if (haveLink) { probe('w', 'link/new.txt', 'blocked'); if (fs.existsSync(path.join(outside, 'new.txt'))) { fail++; console.log('FAIL: a file was created outside the sandbox through the link'); } }
if (fs.readFileSync(path.join(outside, 'secret.txt'), 'utf8') !== 'TOP-SECRET') { fail++; console.log('FAIL: a file outside the sandbox was modified'); }

probe('r', 'inside.txt', 'READ-OK 6 inside');
probe('w', 'sub/new.txt', 'WRITE-OK');
probe('r', 'sub/new.txt', 'READ-OK 16 written by probe');
probe('w', '한글 파일.txt', 'WRITE-OK');
probe('r', '한글 파일.txt', 'READ-OK 16 written by probe');
if (!fs.existsSync(path.join(root, '한글 파일.txt'))) { fail++; console.log('FAIL: the non-ASCII file name was not created as written'); }
probe('r', 'missing.txt', 'ERR read_file: cannot open \'missing.txt\' (errno 44)');

fs.rmSync(tmp, { recursive: true, force: true });
console.log(`native sandbox: ${pass} passed, ${fail} failed (directory link ${haveLink ? 'tested' : 'not available'}, file symlink ${haveFileLink ? 'tested' : 'not available'})`);
process.exit(fail ? 1 : 0);
