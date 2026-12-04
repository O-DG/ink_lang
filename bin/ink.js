#!/usr/bin/env node
// Ink command-line interface.
import fs from 'node:fs';
import path from 'node:path';
import http from 'node:http';
import { fileURLToPath } from 'node:url';
import { compile, VERSION } from '../src/compiler.js';
import { formatDiag } from '../src/diag.js';
import { instantiate, InkTrap, CapabilityError } from '../src/host.js';

const USAGE = `ink ${VERSION} — AI-first, memory-safe, capability-secure language for WebAssembly

Usage:
  ink run <file.ink> [options] [-- args...]   compile and run
  ink build <file.ink> [-o out] [--target=js|c]  compile to WebAssembly (default), JavaScript, or C for a native executable
  ink check <file.ink> [--json]               type-check only; --json prints machine-readable diagnostics
  ink info <file.ink>                         print API, effects and required capabilities as JSON
  ink exec <file.wasm> [options] [-- args...] run a previously built module
  ink playground [--port=8080]                serve the in-browser playground on localhost
  ink version

Run options:
  --allow=io,fs,time,env,rand   grant only these capabilities (default: what the program declares)
  --dir=PATH                    directory the 'fs' capability may access (default: current directory)
  --target=js                   use the JavaScript back end (no WebAssembly GC needed)

Exit codes: 0 ok, 1 compile error, 2 usage error, 3 runtime trap, 4 capability denied`;

const argv = process.argv.slice(2);
const dashdash = argv.indexOf('--');
const progArgs = dashdash >= 0 ? argv.slice(dashdash + 1) : [];
const args = dashdash >= 0 ? argv.slice(0, dashdash) : argv;
const cmd = args[0];
const flags = args.filter((a) => a.startsWith('-'));
const pos = args.slice(1).filter((a, i, arr) => !a.startsWith('-') && arr[i - 1] !== '-o');
const flag = (name) => flags.includes(name);
const flagValue = (name) => {
  const f = flags.find((a) => a.startsWith(name + '='));
  return f ? f.slice(name.length + 1) : null;
};

const KNOWN_FLAGS = ['--json', '--brief', '-o', '--help', '-h', '--version', '-v'];
const VALUE_FLAGS = ['--target', '--allow', '--dir', '--port'];
function checkFlags() {
  for (const a of flags) {
    if (KNOWN_FLAGS.includes(a)) continue;
    const eq = a.indexOf('=');
    if (eq > 0 && VALUE_FLAGS.includes(a.slice(0, eq))) continue;
    if (VALUE_FLAGS.includes(a)) usage(`write ${a}=VALUE (without a space)`);
    usage(`unknown option '${a}'`);
  }
}

function usage(msg) {
  if (msg) console.error(`error: ${msg}\n`);
  console.error(USAGE);
  process.exit(2);
}

function compileFile(file, json) {
  if (!file) usage('missing input file');
  let src;
  try { src = fs.readFileSync(file, 'utf8'); } catch (e) { console.error(`error: cannot read '${file}': ${e.message}`); process.exit(2); }
  const res = compile(src, {
    file: file.replace(/\\/g, '/'),
    readFile: (p) => { try { return fs.readFileSync(p, 'utf8'); } catch { return null; } },
    target: flagValue('--target') ?? 'wasm',
  });
  if (!res.ok) {
    if (json) console.log(JSON.stringify({ ok: false, file, diagnostics: res.diagnostics }, null, 2));
    else {
      for (const d of res.diagnostics) console.error(formatDiag(d, d.file ?? file, res.sources[d.file ?? file]) + '\n');
      console.error(`${res.diagnostics.length} error(s)`);
    }
    process.exit(1);
  }
  return res;
}

// File access for the 'fs' capability, confined to one directory.
// File access for modules run with the `fs` capability: regular files below
// rootDir only. Every check is made on the file that was actually opened
// (identity and link count from fstat), so swapping a directory for a link
// while the module runs cannot redirect it; links and junctions are never
// followed, files with more than one hard link are refused, and on Windows
// device names and alternate data streams are refused.
const WIN_DEVICE = /^(con|prn|aux|nul|conin\$|conout\$|com[0-9]|lpt[0-9])$/i;
function sandboxFs(rootDir) {
  const root = fs.realpathSync(path.resolve(rootDir));
  const same = (a, b) => a.dev === b.dev && a.ino === b.ino;
  // lstat of every component below the root; null if any of them is a link or missing
  const walk = (parts) => {
    let cur = root;
    let st = null;
    for (const p of parts) {
      cur = path.join(cur, p);
      try { st = fs.lstatSync(cur, { bigint: true }); } catch { return null; }
      if (st.isSymbolicLink()) return null;
    }
    return st;
  };
  return {
    open(rel, mode) {
      if (typeof rel !== 'string' || rel === '' || rel.includes('\0') || rel.includes(':') || rel.includes('\\') || rel.startsWith('/')) return 76; // ENOTCAPABLE
      const parts = rel.split('/').filter((p) => p !== '' && p !== '.');
      if (parts.length === 0) return 31;
      for (const p of parts) {
        if (p === '..') return 76;
        if (process.platform === 'win32' && WIN_DEVICE.test(p.split('.')[0].replace(/[ .]+$/, ''))) return 76;
      }
      const dirSt = walk(parts.slice(0, -1));
      if (parts.length > 1 && (!dirSt || !dirSt.isDirectory())) return dirSt ? 76 : 44;
      const full = path.join(root, ...parts);
      let fd;
      let created = false;
      try {
        try {
          // never truncate before the checks; never follow a link at the end
          fd = fs.openSync(full, (mode === 'w' ? fs.constants.O_RDWR : fs.constants.O_RDONLY) | (fs.constants.O_NOFOLLOW ?? 0));
        } catch (e) {
          if (mode !== 'w' || e.code !== 'ENOENT') throw e;
          fd = fs.openSync(full, 'wx');
          created = true;
        }
        const st = fs.fstatSync(fd, { bigint: true });
        const now = walk(parts); // the path as it is after the open must lead, without links, to this very file
        const ok = st.isFile() && st.nlink === 1n && now !== null && same(st, now);
        if (!ok) {
          if (created && now !== null && same(st, now)) { try { fs.unlinkSync(full); } catch { /* ignore */ } }
          fs.closeSync(fd);
          return st.isDirectory() ? 31 : 76;
        }
        if (mode === 'w') fs.ftruncateSync(fd, 0);
        return { fd };
      } catch (e) {
        if (fd !== undefined) { try { fs.closeSync(fd); } catch { /* ignore */ } }
        if (e.code === 'EISDIR') return 31;
        if (e.code === 'ELOOP') return 76;
        return e.code === 'ENOENT' ? 44 : e.code === 'EACCES' || e.code === 'EPERM' ? 2 : 29;
      }
    },
    read: (h, buf) => fs.readSync(h.fd, buf, 0, buf.length, null),
    write: (h, bytes) => fs.writeSync(h.fd, bytes),
    close: (h) => fs.closeSync(h.fd),
  };
}

function execute(code, file) {
  const allowArg = flagValue('--allow');
  const allow = allowArg === null ? undefined : allowArg.split(',').filter(Boolean);
  const stdinBuf = Buffer.alloc(65536);
  let inst;
  try {
    inst = instantiate(code, {
      allow,
      args: [file, ...progArgs],
      fs: sandboxFs(flagValue('--dir') ?? '.'),
      stdout: (b) => fs.writeSync(1, b),
      stderr: (b) => fs.writeSync(2, b),
      stdin: (buf) => {
        try {
          const n = fs.readSync(0, stdinBuf, 0, Math.min(buf.length, stdinBuf.length), null);
          buf.set(stdinBuf.subarray(0, n));
          return n;
        } catch (e) {
          if (e.code === 'EOF' || e.code === 'EAGAIN') return 0;
          throw e;
        }
      },
      now: () => process.hrtime.bigint(),
    });
  } catch (e) {
    console.error(`error: ${e.message}`);
    process.exit(e instanceof CapabilityError ? 4 : 1);
  }
  if (typeof inst.exports._start !== 'function') {
    console.error(`error: '${file}' has no 'main' function to run`);
    process.exit(1);
  }
  try {
    inst.run();
    if (inst.exitCode) process.exit(inst.exitCode & 255);
  } catch (e) {
    if (e instanceof InkTrap) {
      console.error(`${file}: runtime error: ${e.message}`);
      const frames = String(e.cause?.stack ?? '').split('\n').filter((l) => l.includes('wasm://')).slice(0, 8);
      if (frames.length) console.error(frames.join('\n'));
      process.exit(3);
    }
    if (e instanceof CapabilityError) { console.error(`error: ${e.message}`); process.exit(4); }
    throw e;
  }
}

checkFlags();
switch (cmd) {
  case 'run': {
    const res = compileFile(pos[0], false);
    if (res.c) usage("--target=c produces C source: use 'ink build --target=c' and a C compiler");
    execute(res.wasm ?? res.load(), pos[0]);
    break;
  }
  case 'exec': {
    if (!pos[0]) usage('missing input file');
    execute(fs.readFileSync(pos[0]), pos[0]);
    break;
  }
  case 'build': {
    const res = compileFile(pos[0], false);
    const oi = args.indexOf('-o');
    const outFile = oi >= 0 ? args[oi + 1] : path.basename(pos[0]).replace(/\.ink$/, '') + (res.c ? '.c' : res.js ? '.mjs' : '.wasm');
    if (!outFile) usage('missing file name after -o');
    fs.writeFileSync(outFile, res.c ?? res.js ?? res.wasm);
    console.log(`wrote ${outFile} (${(res.c ?? res.js ?? res.wasm).length} bytes); capabilities: [${res.capabilities.join(', ')}]`);
    break;
  }
  case 'check': {
    const res = compileFile(pos[0], flag('--json'));
    if (flag('--json')) console.log(JSON.stringify({ ok: true, file: pos[0], diagnostics: [] }, null, 2));
    else console.log(`ok: ${pos[0]} (capabilities: [${res.capabilities.join(', ')}])`);
    break;
  }
  case 'info': {
    const res = compileFile(pos[0], true);
    console.log(JSON.stringify({ ok: true, file: pos[0], files: res.files, wasmBytes: res.wasm?.length ?? null, capabilities: res.capabilities, imports: res.imports, exports: res.exports, functions: res.api }, null, 2));
    break;
  }
  case 'playground': {
    // Static file server for playground/ and src/ only, bound to localhost.
    const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
    const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.wasm': 'application/wasm' };
    const port = Number(flagValue('--port') ?? 8080);
    http.createServer((req, res) => {
      let rel;
      try { rel = decodeURIComponent(new URL(req.url, 'http://localhost').pathname); } catch { rel = '/'; }
      if (rel === '/') { res.writeHead(302, { Location: '/playground/index.html' }); res.end(); return; }
      const file = path.resolve(root, '.' + rel);
      const allowed = [path.join(root, 'playground') + path.sep, path.join(root, 'src') + path.sep];
      if (!allowed.some((dir) => file.startsWith(dir)) || !types[path.extname(file)] || !fs.existsSync(file)) {
        res.writeHead(404, { 'Content-Type': 'text/plain' }); res.end('not found'); return;
      }
      res.writeHead(200, { 'Content-Type': types[path.extname(file)], 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
      res.end(fs.readFileSync(file));
    }).listen(port, '127.0.0.1', () => console.log(`Ink playground: http://127.0.0.1:${port}/`));
    break;
  }
  case 'version': case '--version': case '-v':
    console.log(VERSION);
    break;
  case undefined: case 'help': case '--help': case '-h':
    console.log(USAGE);
    break;
  default:
    usage(`unknown command '${cmd}'`);
}
