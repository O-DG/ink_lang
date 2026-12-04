// Minimal, portable host for Ink programs (Node, Deno, Bun, browsers).
//
// An Ink module can only reach the outside world through the WASI functions it
// imports, and it imports a function only if the program uses the matching
// capability. The host grants capabilities explicitly: a module that asks for
// something that was not granted is refused before any code runs, and every
// host call re-checks the grant (so a hand-made module cannot lie its way in).
//
// The same host serves both back ends: WebAssembly modules (Uint8Array) and
// modules produced by the JavaScript back end (a factory function).
// This file has no dependencies: together with a compiled .wasm module it is
// everything a web page needs.
const TRAP = {
  1: 'integer overflow',
  2: 'division by zero',
  3: 'index out of bounds',
  4: 'pop from empty array',
  5: 'unwrap of none',
  6: 'panic',
  7: 'shift amount out of range (must be 0..63)',
  8: 'invalid array length',
  9: 'float out of Int range (or NaN) in Int(x)',
};

const WASI = 'wasi_snapshot_preview1';
const CAP_OF_IMPORT = { clock_time_get: 'time', path_open: 'fs', fd_close: 'fs', args_sizes_get: 'env', args_get: 'env', random_get: 'rand', proc_exit: 'env' };
const CAP_ORDER = ['io', 'fs', 'time', 'env', 'rand'];
const E = { BADF: 8, FAULT: 21, INVAL: 28, IO: 29, NOENT: 44, NOSYS: 52 };

export class InkTrap extends Error {
  constructor(message, kind, line, file) {
    super(message);
    this.name = 'InkTrap';
    this.kind = kind;
    this.line = line;
    this.file = file ?? null;
  }
}
// Thrown by proc_exit to unwind the program; `call` turns it into an exit code.
class InkExit extends Error {
  constructor(code) { super('exit'); this.code = code; }
}
export class CapabilityError extends Error {
  constructor(message) { super(message); this.name = 'CapabilityError'; }
}

// Uniform description of a compiled module, whichever back end produced it.
function describe(code) {
  if (typeof code === 'function') { // JavaScript back end: factory with metadata
    return {
      imports: (code.imports ?? []).map((name) => ({ module: WASI, name })),
      caps: code.capabilities ?? [],
      files: code.files ?? [],
      link: (imports) => code(imports[WASI]),
      isTrap: (e) => e instanceof Error && e.inkTrap === true,
    };
  }
  // a compiled module (from WebAssembly.compile) or the bytes of one
  const module = code instanceof WebAssembly.Module ? code : new WebAssembly.Module(code);
  const text = (name) => {
    const secs = WebAssembly.Module.customSections(module, name);
    return secs.length ? new TextDecoder().decode(secs[0]) : null;
  };
  let files = [];
  try { files = JSON.parse(text('ink.files') ?? '[]'); } catch { /* ignore */ }
  return {
    imports: WebAssembly.Module.imports(module),
    caps: (text('ink.caps') ?? '').split(','),
    files,
    link: (imports) => new WebAssembly.Instance(module, imports).exports,
    isTrap: (e) => e instanceof WebAssembly.RuntimeError,
  };
}

function capabilitiesOf(desc) {
  const caps = new Set();
  let stdio = false;
  for (const im of desc.imports) {
    if (im.module !== WASI) caps.add(`unknown:${im.module}.${im.name}`);
    else if (im.name === 'fd_write' || im.name === 'fd_read') stdio = true;
    else caps.add(CAP_OF_IMPORT[im.name] ?? `unknown:${im.module}.${im.name}`);
  }
  for (const c of desc.caps) if (CAP_ORDER.includes(c)) caps.add(c);
  // fd_read/fd_write without file access can only mean standard streams.
  if (stdio && !caps.has('fs')) caps.add('io');
  return [...caps].sort((a, b) => CAP_ORDER.indexOf(a) - CAP_ORDER.indexOf(b));
}

/** Capabilities a compiled module requires (from its imports and declared metadata). */
export function requiredCapabilities(code) {
  return capabilitiesOf(describe(code));
}

/**
 * Instantiate an Ink module.
 * @param {Uint8Array | Function} code  a WebAssembly binary, or a factory from the JavaScript back end
 * @param {{ allow?: string[],
 *           stdout?: (bytes: Uint8Array) => void, stderr?: (bytes: Uint8Array) => void,
 *           stdin?: (buf: Uint8Array) => number, now?: () => bigint, args?: string[],
 *           random?: (buf: Uint8Array) => void,
 *           fs?: { open(path: string, mode: 'r' | 'w'): any, read(handle: any, buf: Uint8Array): number,
 *                  write(handle: any, bytes: Uint8Array): number, close(handle: any): void } }} opts
 *        `fs.open` returns a handle object, or a WASI errno number on failure.
 */
function setup(code, opts) {
  const desc = describe(code);
  const need = capabilitiesOf(desc);
  const granted = new Set(opts.allow ?? need);
  const denied = need.filter((c) => !granted.has(c));
  if (denied.length) throw new CapabilityError(`capability denied: program requires [${need.join(', ')}] but only [${[...granted].join(', ')}] granted`);
  const require = (cap) => { if (!granted.has(cap)) throw new CapabilityError(`capability denied: program used '${cap}' without declaring it`); };

  let memory;
  const view = () => new DataView(memory.buffer);
  const std = [opts.stdin, opts.stdout ?? (() => {}), opts.stderr ?? (() => {})];
  const handles = new Map(); // fd (>= 4) -> fs handle
  let nextFd = 4;
  // The host never trusts pointers coming from the module (it may be a hand-made
  // .wasm run with `ink exec`): every range is validated against the memory size.
  const inMem = (ptr, len) => ptr >= 0 && len >= 0 && ptr + len <= memory.buffer.byteLength;
  const iovecs = (iovs, n) => {
    if (n < 0 || n > 1024 || !inMem(iovs, n * 8)) return null;
    const dv = view(), list = [];
    for (let i = 0; i < n; i++) {
      const ptr = dv.getUint32(iovs + i * 8, true), len = dv.getUint32(iovs + i * 8 + 4, true);
      if (!inMem(ptr, len)) return null;
      list.push([ptr, len]);
    }
    return list;
  };
  const wasi = {
    fd_write(fd, iovs, iovsLen, nwritten) {
      const list = iovecs(iovs, iovsLen);
      if (!list || !inMem(nwritten, 4)) return E.FAULT;
      let total = 0;
      if (fd === 1 || fd === 2) {
        require('io');
        for (const [ptr, len] of list) { std[fd](new Uint8Array(memory.buffer, ptr, len).slice()); total += len; }
      } else {
        require('fs');
        const h = handles.get(fd);
        if (h === undefined) return E.BADF;
        try {
          for (const [ptr, len] of list) total += opts.fs.write(h, new Uint8Array(memory.buffer, ptr, len).slice());
        } catch { return E.IO; }
      }
      view().setUint32(nwritten, total, true);
      return 0;
    },
    fd_read(fd, iovs, iovsLen, nread) {
      const list = iovecs(iovs, iovsLen);
      if (!list || !inMem(nread, 4)) return E.FAULT;
      let total = 0;
      require(fd === 0 ? 'io' : 'fs');
      if (list.length) {
        const [ptr, len] = list[0];
        const buf = new Uint8Array(memory.buffer, ptr, len);
        if (fd === 0) {
          if (opts.stdin) total = opts.stdin(buf) | 0;
        } else {
          const h = handles.get(fd);
          if (h === undefined) return E.BADF;
          try { total = opts.fs.read(h, buf) | 0; } catch { return E.IO; }
        }
        total = Math.max(0, Math.min(len, total));
      }
      view().setUint32(nread, total, true);
      return 0;
    },
    clock_time_get(id, precision, ptr) {
      require('time');
      if (!inMem(ptr, 8)) return E.FAULT;
      // id 0 is the wall clock (since 1970), id 1 a clock that only moves forward
      const t = opts.now ? opts.now() : id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
      view().setBigUint64(ptr, BigInt.asUintN(64, t), true);
      return 0;
    },
    path_open(dirfd, dirflags, pathPtr, pathLen, oflags, rightsBase, rightsInheriting, fdflags, fdPtr) {
      require('fs');
      if (!inMem(pathPtr, pathLen) || !inMem(fdPtr, 4)) return E.FAULT;
      if (dirfd !== 3) return E.BADF;
      if (!opts.fs) return E.NOSYS;
      let path;
      try { path = new TextDecoder('utf-8', { fatal: true }).decode(new Uint8Array(memory.buffer, pathPtr, pathLen)); } catch { return E.INVAL; }
      if (path.includes('\0')) return E.INVAL;
      let h;
      try { h = opts.fs.open(path, (oflags & 1) !== 0 ? 'w' : 'r'); } catch { return E.IO; }
      if (typeof h === 'number') return h || E.IO;
      const fd = nextFd++;
      handles.set(fd, h);
      view().setUint32(fdPtr, fd, true);
      return 0;
    },
    fd_close(fd) {
      require('fs');
      const h = handles.get(fd);
      if (h === undefined) return E.BADF;
      handles.delete(fd);
      try { opts.fs.close(h); } catch { return E.IO; }
      return 0;
    },
    args_sizes_get(argcPtr, sizePtr) {
      require('env');
      if (!inMem(argcPtr, 4) || !inMem(sizePtr, 4)) return E.FAULT;
      const enc = (opts.args ?? []).map((a) => new TextEncoder().encode(a));
      view().setUint32(argcPtr, enc.length, true);
      view().setUint32(sizePtr, enc.reduce((n, a) => n + a.length + 1, 0), true);
      return 0;
    },
    args_get(argvPtr, bufPtr) {
      require('env');
      const enc = (opts.args ?? []).map((a) => new TextEncoder().encode(a));
      const size = enc.reduce((n, a) => n + a.length + 1, 0);
      if (!inMem(argvPtr, enc.length * 4) || !inMem(bufPtr, size)) return E.FAULT;
      const dv = view(), bytes = new Uint8Array(memory.buffer);
      let p = bufPtr;
      enc.forEach((a, i) => { dv.setUint32(argvPtr + i * 4, p, true); bytes.set(a, p); bytes[p + a.length] = 0; p += a.length + 1; });
      return 0;
    },
    proc_exit(code) {
      require('env');
      throw new InkExit(code | 0);
    },
    random_get(ptr, len) {
      require('rand');
      if (!inMem(ptr, len)) return E.FAULT;
      const buf = new Uint8Array(memory.buffer, ptr, len);
      if (opts.random) opts.random(buf);
      else for (let i = 0; i < len; i += 65536) globalThis.crypto.getRandomValues(buf.subarray(i, Math.min(len, i + 65536)));
      return 0;
    },
  };
  const imports = { [WASI]: {} };
  const guarded = (fn) => (...a) => {
    if (!memory) return E.INVAL; // called before the module finished starting
    try { return fn(...a); } catch (e) { if (e instanceof TypeError || e instanceof RangeError) return E.INVAL; throw e; }
  };
  for (const im of desc.imports) {
    if (im.module === WASI && Object.hasOwn(wasi, im.name)) imports[WASI][im.name] = guarded(wasi[im.name]);
    else throw new Error(`unsupported import ${im.module}.${im.name}`);
  }
  let exports;
  const finish = (linked) => {
  exports = linked;
  memory = exports.memory;
  if (!memory || !(memory.buffer instanceof ArrayBuffer)) throw new Error('not an Ink module: no exported memory');
  const files = Array.isArray(desc.files) ? desc.files : [];

  /** Calls an exported function, converting traps into InkTrap. */
  function call(name, ...args) {
    const fn = exports[name];
    if (typeof fn !== 'function') throw new Error(`no exported function '${name}'`);
    try {
      return fn(...args);
    } catch (e) {
      if (e instanceof InkExit) { api.exitCode = e.code; return undefined; }
      const t = toTrap(e);
      if (t !== e) t.cause = e;
      throw t;
    }
  }
  // Text that comes from the module (file names, panic messages) must not carry
  // terminal control sequences or fake extra lines.
  const clean = (s) => s.replace(/[\u0000-\u0008\u000a-\u001f\u007f-\u009f]/g, (c) => (c === '\n' ? '\\n' : '?'));
  function toTrap(e) {
    try { return toTrap1(e); } catch { return new InkTrap('runtime error: the module reported an invalid trap', 'invalid trap', 0); }
  }
  function toTrap1(e) {
    if (e instanceof RangeError && /call stack/i.test(e.message)) return new InkTrap('stack overflow (recursion too deep)', 'stack overflow', 0);
    if (!desc.isTrap(e)) return e;
    const gk = exports.__trap_kind, gl = exports.__trap_line;
    if (!gk || !gl || typeof gk.value !== 'number') return new InkTrap(`runtime error: ${e.message}`, e.message, 0);
    const kind = gk.value, loc = gl.value >>> 0;
    try { gk.value = 0; } catch { /* an immutable global in a hand-written module */ }
    const line = loc & 0xfffff, fi = loc >>> 20;
    const file = typeof files[fi] === 'string' ? clean(files[fi]).slice(0, 1000) : null;
    const at = line ? (fi > 0 && file ? ` at ${file}:${line}` : ` at line ${line}`) : '';
    if (kind === 6) {
      const size = memory.buffer.byteLength;
      const len = size < 1028 ? 0 : Math.max(0, Math.min(view().getUint32(24, true), 3072, size - 1024));
      const msg = clean(new TextDecoder().decode(new Uint8Array(memory.buffer, Math.min(1024, size), len)));
      return new InkTrap(`panic${at}: ${msg}`, 'panic', line, file);
    }
    if (kind && TRAP[kind]) return new InkTrap(`${TRAP[kind]}${at}`, TRAP[kind], line, file);
    return new InkTrap(`runtime error: ${e.message}`, e.message, 0);
  }
  /** `exitCode` is the status passed to exit(), or 0. */
  const api = { exports, call, capabilities: need, run: () => call('_start'), exitCode: 0 };
  return api;
  };
  return { desc, imports, finish };
}

/**
 * Instantiate an Ink module (see setup for the options).
 * @param {Uint8Array | WebAssembly.Module | Function} code  WebAssembly bytes or module, or a factory from the JavaScript back end
 */
export function instantiate(code, opts = {}) {
  const s = setup(code, opts);
  return s.finish(s.desc.link(s.imports));
}

/**
 * The same, compiling and linking asynchronously. Browsers only allow small
 * modules to be compiled synchronously on the main thread (pages, content
 * scripts), so this is the form to use there.
 */
export async function instantiateAsync(code, opts = {}) {
  if (typeof code === 'function') return instantiate(code, opts);
  const module = code instanceof WebAssembly.Module ? code : await WebAssembly.compile(code);
  const s = setup(module, opts);
  const instance = await WebAssembly.instantiate(module, s.imports); // a Module gives the Instance itself
  return s.finish(instance.exports);
}
