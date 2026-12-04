// Ink -> WebAssembly (GC) code generator.
//
// Design notes
//  * No linear-memory data structures: every Ink value is either a number or a
//    WebAssembly GC reference. Memory safety is therefore enforced twice — by the
//    Ink type checker and again by the WebAssembly validator of the host VM.
//  * A single 64 KiB linear memory page is used only as a scratch buffer for
//    host I/O (WASI iovecs) and for panic messages.
//  * All runtime errors detected by Ink call $trap(kind, line) so that the host
//    can report *what* failed and *where*.

export const TRAP = {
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

// ---- encoding helpers ------------------------------------------------------
function uleb(n) {
  const out = [];
  do {
    let b = n & 0x7f;
    n = Math.floor(n / 128);
    if (n !== 0) b |= 0x80;
    out.push(b);
  } while (n !== 0);
  return out;
}
function sleb(v) {
  let n = BigInt(v);
  const out = [];
  for (;;) {
    const b = Number(n & 0x7fn);
    n >>= 7n;
    if ((n === 0n && (b & 0x40) === 0) || (n === -1n && (b & 0x40) !== 0)) { out.push(b); return out; }
    out.push(b | 0x80);
  }
}
const utf8 = new TextEncoder();
function name(s) { const b = utf8.encode(s); return [...uleb(b.length), ...b]; }
function append(dst, src) { for (let i = 0; i < src.length; i++) dst.push(src[i]); }
function section(id, content) { const out = [id, ...uleb(content.length)]; append(out, content); return out; }
function f64bytes(x) { return [...new Uint8Array(new Float64Array([x]).buffer)]; }

const I32 = 0x7f, I64 = 0x7e, F64 = 0x7c;
const MIN_I64 = -(1n << 63n), MAX_I64 = (1n << 63n) - 1n;

// ---- module generator ------------------------------------------------------
export function generate(prog, opts = {}) {
  const { structs, enums, fns } = prog;
  const files = opts.files ?? []; // source files; index 0 is the root file
  const fileIdx = (file) => { const i = files.indexOf(file); return i < 0 ? 0 : i; };

  // Reachability: only functions reachable from `main` / `pub` functions are emitted.
  const reach = new Set();
  const work = [];
  for (const f of fns.values()) if (!f.prelude && (f.name === 'main' || f.pub)) { reach.add(f.name); work.push(f); }
  while (work.length) {
    const f = work.pop();
    for (const c of f.calls) if (!reach.has(c)) { reach.add(c); work.push(fns.get(c)); }
  }
  const live = [...fns.values()].filter((f) => reach.has(f.name));
  const intr = new Set();
  for (const f of live) for (const i of f.intr) intr.add(i);

  // --- types ---
  const gcTypes = []; // bytes per GC type (single rec group)
  const typeCache = new Map();
  function newType(key, make) {
    if (typeCache.has(key)) return typeCache.get(key);
    const idx = gcTypes.length;
    gcTypes.push(null);
    typeCache.set(key, idx);
    gcTypes[idx] = make();
    return idx;
  }
  const STR = newType('str', () => [0x5e, 0x78, 0x01]); // (array (mut i8))
  const refType = (idx) => [0x63, ...sleb(idx)]; // (ref null $idx)

  const isPlainEnum = (t) => t.k === 'enum' && enums.get(t.name).plain;
  const isRef = (t) => t.k === 'str' || t.k === 'array' || t.k === 'struct' || t.k === 'res' || t.k === 'fn' || (t.k === 'enum' && !isPlainEnum(t));
  const vkey = (t) => vt(t).join(',');

  // Array element storage: Bool arrays are packed to one byte per element.
  const packed = (elem) => elem.k === 'bool';
  const skey = (elem) => (packed(elem) ? 'i8' : vkey(elem));
  const getOp = (elem) => (packed(elem) ? 0x0d : 0x0b); // array.get_u / array.get
  function arrayIdx(elem) { return newType('arr:' + skey(elem), () => [0x5e, ...(packed(elem) ? [0x78] : vt(elem)), 0x01]); }
  function listIdx(elem) {
    return newType('list:' + skey(elem), () => [0x5f, 2, ...refType(arrayIdx(elem)), 0x01, I32, 0x01]);
  }
  function structIdx(sname) {
    return newType('struct:' + sname, () => {
      const st = structs.get(sname);
      const out = [0x5f, ...uleb(st.fields.length)];
      for (const f of st.fields) out.push(...vt(f.ty), f.mut ? 1 : 0);
      return out;
    });
  }
  function enumBase(ename) {
    const key = 'enum:' + ename;
    if (typeCache.has(key)) return typeCache.get(key);
    const en = enums.get(ename);
    const base = gcTypes.length;
    typeCache.set(key, base);
    gcTypes.push([0x50, 0x00, 0x5f, 0x01, I32, 0x00]); // (sub (struct (field i32)))
    en.variants.forEach((v, i) => { typeCache.set(`variant:${ename}:${i}`, base + 1 + i); gcTypes.push(null); });
    en.variants.forEach((v, i) => {
      const out = [0x4f, 0x01, ...uleb(base), 0x5f, ...uleb(v.fields.length + 1), I32, 0x00];
      for (const ft of v.fields) out.push(...vt(ft), 0x00);
      gcTypes[base + 1 + i] = out;
    });
    return base;
  }
  function variantIdx(ename, tag) { enumBase(ename); return typeCache.get(`variant:${ename}:${tag}`); }
  // T! is (struct (field err (ref null $str)) (field val T)); err == null means ok.
  function resIdx(inner) { return newType('res:' + vkey(inner), () => [0x5f, 2, ...refType(STR), 0x00, ...vt(inner), 0x00]); }
  // Function values are closures: (struct (field code (ref $ft)) captures...), where
  // $ft = (func (param closure) params... (result ...)). One pair of types per signature.
  function closSig(t) {
    const key = 'clos:' + t.params.map(vkey).join(';') + '>' + (t.ret.k === 'unit' ? '' : vkey(t.ret));
    if (typeCache.has(key)) return typeCache.get(key);
    const base = gcTypes.length, ft = base + 1;
    const sig = { base, ft };
    typeCache.set(key, sig);
    gcTypes.push([0x50, 0x00, 0x5f, 0x01, ...refType(ft), 0x00], null);
    const params = [refType(base), ...t.params.map(vt)];
    const results = t.ret.k === 'unit' ? [] : [vt(t.ret)];
    gcTypes[ft] = [0x60, ...uleb(params.length), ...params.flat(), ...uleb(results.length), ...results.flat()];
    return sig;
  }
  const funcRefs = new Set(); // functions referenced by ref.func (must be declared in an element segment)
  let lambdaCount = 0;
  function boxIdx(inner) { const v = vt(inner); return newType('box:' + v[0], () => [0x5f, 1, ...v, 0x00]); }

  // Ink type -> wasm value type bytes
  function vt(t) {
    switch (t.k) {
      case 'int': return [I64];
      case 'float': return [F64];
      case 'bool': return [I32];
      case 'str': return refType(STR);
      case 'array': return refType(listIdx(t.elem));
      case 'struct': return refType(structIdx(t.name));
      case 'enum': return isPlainEnum(t) ? [I32] : refType(enumBase(t.name));
      case 'opt': return isRef(t.inner) ? vt(t.inner) : refType(boxIdx(t.inner));
      case 'res': return refType(resIdx(t.inner));
      case 'fn': return refType(closSig(t).base);
    }
    throw new Error('no wasm type for ' + t.k);
  }
  const heapIdx = (t) => {
    const v = vt(t);
    return v.slice(1);
  };

  const funcTypes = [], funcTypeKeys = new Map();
  function ftype(params, results) {
    const key = params.map((p) => p.join('.')).join(',') + '>' + results.map((p) => p.join('.')).join(',');
    if (funcTypeKeys.has(key)) return funcTypeKeys.get(key);
    const bytes = [0x60, ...uleb(params.length), ...params.flat(), ...uleb(results.length), ...results.flat()];
    funcTypes.push(bytes);
    funcTypeKeys.set(key, funcTypes.length - 1);
    return funcTypes.length - 1;
  }

  // --- imports (capabilities) ---
  const imports = [];
  const importIdx = {};
  const WASI = 'wasi_snapshot_preview1';
  const addImport = (key, wasiName, params, when) => {
    if (!when.some((i) => intr.has(i))) return;
    importIdx[key] = imports.length;
    imports.push({ mod: WASI, name: wasiName, type: ftype(params, [[I32]]) });
  };
  addImport('fd_write', 'fd_write', [[I32], [I32], [I32], [I32]], ['__fd_write', '__ffd_write']);
  addImport('fd_read', 'fd_read', [[I32], [I32], [I32], [I32]], ['__fd_read', '__ffd_read']);
  addImport('clock', 'clock_time_get', [[I32], [I64], [I32]], ['__clock']);
  addImport('path_open', 'path_open', [[I32], [I32], [I32], [I32], [I32], [I64], [I64], [I32], [I32]], ['__path_open']);
  addImport('fd_close', 'fd_close', [[I32]], ['__fd_close']);
  addImport('args_sizes', 'args_sizes_get', [[I32], [I32]], ['__args_sizes']);
  addImport('args_get', 'args_get', [[I32], [I32]], ['__args_get']);
  addImport('random', 'random_get', [[I32], [I32]], ['__random']);
  if (intr.has('__exit')) { importIdx.proc_exit = imports.length; imports.push({ mod: WASI, name: 'proc_exit', type: ftype([[I32]], []) }); }

  // --- functions ---
  const funcs = []; // {name, type, locals:[vt], body:[]}
  const fnIndex = new Map();
  live.forEach((f, i) => { fnIndex.set(f.name, imports.length + i); funcs.push(null); });
  const helperIdx = new Map();
  function helper(key, build) {
    if (helperIdx.has(key)) return helperIdx.get(key);
    const idx = imports.length + funcs.length;
    helperIdx.set(key, idx);
    funcs.push(null);
    funcs[idx - imports.length] = build();
    return idx;
  }

  // --- globals / data ---
  const G_TRAP_KIND = 0, G_TRAP_LINE = 1;
  // Immutable heap constants (string literals, payload-free enum variants) are
  // allocated once by the start function and then shared.
  const constGlobals = []; // {type: valtype bytes, heap: heaptype bytes, init: code bytes}
  const constKeys = new Map();
  const dataSegs = [];
  let dataLen = 0;
  function constGlobal(key, make) {
    if (constKeys.has(key)) return constKeys.get(key);
    constGlobals.push(make());
    constKeys.set(key, 2 + constGlobals.length - 1);
    return 2 + constGlobals.length - 1;
  }
  function strGlobal(bytes) {
    return constGlobal('s:' + Array.from(bytes).join(','), () => {
      // all string literals share one passive data segment (engines limit the number of segments)
      const offset = dataLen;
      dataSegs.push(bytes); dataLen += bytes.length;
      return { type: refType(STR), heap: sleb(STR), init: [0x41, ...sleb(offset), 0x41, ...sleb(bytes.length), 0xfb, 0x09, ...uleb(STR), 0] };
    });
  }
  function variantGlobal(ename, tag) {
    return constGlobal(`v:${ename}:${tag}`, () => {
      const base = enumBase(ename);
      return { type: refType(base), heap: sleb(base), init: [0x41, ...sleb(tag), 0xfb, 0x00, ...uleb(variantIdx(ename, tag))] };
    });
  }

  // --- shared helpers ---
  const trapFn = () => helper('trap', () => ({
    name: '__trap', type: ftype([[I32], [I32]], []), locals: [],
    body: [0x20, 0, 0x24, G_TRAP_KIND, 0x20, 1, 0x24, G_TRAP_LINE, 0x00, 0x0b],
  }));
  const mulSlowFn = () => helper('mul_slow', () => {
    const t = trapFn();
    // (x, y, line) -> x*y, trapping on overflow. local 3 = r
    const b = [];
    b.push(0x20, 0, 0x50, 0x04, 0x40, 0x42, 0, 0x0f, 0x0b); // if x == 0 return 0
    b.push(0x20, 0, 0x20, 1, 0x7e, 0x21, 3); // r = x * y
    b.push(0x20, 0, 0x42, 0x7f, 0x51, 0x04, 0x40); // if x == -1
    b.push(0x20, 1, 0x42, ...sleb(MIN_I64), 0x51, 0x04, 0x40, 0x41, 1, 0x20, 2, 0x10, ...uleb(t), 0x00, 0x0b); //   if y == MIN trap
    b.push(0x20, 3, 0x0f, 0x0b); //   return r
    b.push(0x20, 3, 0x20, 0, 0x7f, 0x20, 1, 0x52, 0x04, 0x40, 0x41, 1, 0x20, 2, 0x10, ...uleb(t), 0x00, 0x0b); // if r / x != y trap
    b.push(0x20, 3, 0x0b);
    return { name: '__mul_checked', type: ftype([[I64], [I64], [I32]], [[I64]]), locals: [[I64]], body: b };
  });
  const mulOvfFn = () => helper('mul_ovf', () => ({
    // (x, y) -> 1 if x*y overflows, else 0. Never traps.
    name: '__mul_overflows', type: ftype([[I64], [I64]], [[I32]]), locals: [],
    body: [
      0x20, 0, 0x50, 0x04, 0x40, 0x41, 0, 0x0f, 0x0b,
      0x20, 0, 0x42, 0x7f, 0x51, 0x04, 0x40, 0x20, 1, 0x42, ...sleb(MIN_I64), 0x51, 0x0f, 0x0b,
      0x20, 0, 0x20, 1, 0x7e, 0x20, 0, 0x7f, 0x20, 1, 0x52, 0x0b,
    ],
  }));
  const pushFn = (elem) => helper('push:' + skey(elem), () => {
    const L = listIdx(elem), A = arrayIdx(elem);
    const l = uleb(L), a = uleb(A);
    // params: 0 = list, 1 = value; locals: 2 = len (i32), 3 = new array
    const b = [];
    b.push(0x20, 0, 0xfb, 0x02, ...l, 1, 0x21, 2); // len = list.len
    b.push(0x20, 2, 0x20, 0, 0xfb, 0x02, ...l, 0, 0xfb, 0x0f, 0x46, 0x04, 0x40); // if len == cap
    b.push(0x20, 2, 0x41, ...sleb(0x3ffffff0), 0x4b, 0x04, 0x40, 0x41, 8, 0x41, 0, 0x10, ...uleb(trapFn()), 0x00, 0x0b); // too large
    b.push(0x20, 2, 0x41, 1, 0x74, 0x41, 4, 0x6a, 0xfb, 0x07, ...a, 0x21, 3); // new = array.new_default(len*2+4)
    b.push(0x20, 3, 0x41, 0, 0x20, 0, 0xfb, 0x02, ...l, 0, 0x41, 0, 0x20, 2, 0xfb, 0x11, ...a, ...a); // array.copy
    b.push(0x20, 0, 0x20, 3, 0xfb, 0x05, ...l, 0); // list.data = new
    b.push(0x0b);
    b.push(0x20, 0, 0xfb, 0x02, ...l, 0, 0x20, 2, 0x20, 1, 0xfb, 0x0e, ...a); // data[len] = v
    b.push(0x20, 0, 0x20, 2, 0x41, 1, 0x6a, 0xfb, 0x05, ...l, 1); // list.len = len + 1
    b.push(0x0b);
    return { name: '__push', type: ftype([vt({ k: 'array', elem }), vt(elem)], []), locals: [[I32], refType(A)], body: b };
  });
  const popFn = (elem) => helper('pop:' + skey(elem), () => {
    const L = listIdx(elem), A = arrayIdx(elem);
    const l = uleb(L), a = uleb(A);
    // params: 0 = list, 1 = line; locals: 2 = len
    const b = [];
    b.push(0x20, 0, 0xfb, 0x02, ...l, 1, 0x22, 2, 0x45, 0x04, 0x40, 0x41, 4, 0x20, 1, 0x10, ...uleb(trapFn()), 0x00, 0x0b);
    b.push(0x20, 0, 0x20, 2, 0x41, 1, 0x6b, 0x22, 2, 0xfb, 0x05, ...l, 1); // list.len = --len
    b.push(0x20, 0, 0xfb, 0x02, ...l, 0, 0x20, 2, 0xfb, getOp(elem), ...a); // data[len]
    b.push(0x0b);
    return { name: '__pop', type: ftype([vt({ k: 'array', elem }), [I32]], [vt(elem)]), locals: [[I32]], body: b };
  });

  // --- per-function code generation ---
  // A named function used as a value: a shared closure whose code forwards to the function.
  function fnRefGlobal(fname) {
    return constGlobal('fnref:' + fname, () => {
      const f = fns.get(fname);
      const sig = closSig({ params: f.params.map((p) => p.ty), ret: f.ret });
      const widx = helper('fnwrap:' + fname, () => {
        const b = [];
        f.params.forEach((_, i) => b.push(0x20, ...uleb(i + 1)));
        b.push(0x10, ...uleb(fnIndex.get(fname)), 0x0b);
        return { name: fname + '.ref', gcType: sig.ft, locals: [], body: b };
      });
      funcRefs.add(widx);
      return { type: refType(sig.base), heap: sleb(sig.base), init: [0xd2, ...uleb(widx), 0xfb, 0x00, ...uleb(sig.base)] };
    });
  }

  // f is a top-level function, or (with `env`) an anonymous function whose first
  // wasm parameter is its closure.
  function genFn(f, env = null) {
    const c = []; // body bytes
    const nParams = f.params.length;
    const nWasmParams = nParams + (env ? 1 : 0);
    const extra = []; // wasm types of non-param locals
    const lmap = [];
    f.locals.forEach((ty, id) => {
      if (id < nParams) { lmap[id] = id + (env ? 1 : 0); return; }
      lmap[id] = nWasmParams + extra.length;
      extra.push(ty.k === 'err' || ty.k === 'never' || ty.k === 'unit' ? [I32] : vt(ty));
    });
    const tmp = (v) => { extra.push(v); return nWasmParams + extra.length - 1; };
    let X = -1, Y = -1, R = -1;
    const xyz = () => { if (X < 0) { X = tmp([I64]); Y = tmp([I64]); R = tmp([I64]); } };

    // Trap location: line in the low 20 bits, source file index above. Prelude internals report 0.
    const LN = (pos) => (f.prelude ? 0 : Math.min(pos.line, 0xfffff) + fileIdx(pos.file) * 0x100000);
    let depth = 0;
    const loopStack = [];

    const op = (...b) => { for (const x of b) c.push(x); };
    const u = (n) => append(c, uleb(n));
    const lget = (i) => { c.push(0x20); u(i); };
    const lset = (i) => { c.push(0x21); u(i); };
    const ltee = (i) => { c.push(0x22); u(i); };
    const i32c = (n) => { c.push(0x41); append(c, sleb(n)); };
    const i64c = (n) => { c.push(0x42); append(c, sleb(n)); };
    const callIdx = (i) => { c.push(0x10); u(i); };
    const gc = (code, ...idx) => { c.push(0xfb, code); for (const i of idx) u(i); };
    const trap = (kind, line) => { i32c(kind); i32c(line); callIdx(trapFn()); c.push(0x00); };
    const ifTrap = (kind, line) => { op(0x04, 0x40); trap(kind, line); op(0x0b); };
    const callFn = (fname) => callIdx(fnIndex.get(fname));

    // Emits: check that the i64 in local `tI` is a valid index for length (i32 on stack producer `pushLen`).
    function boundsCheck(tI, pushLen, line) {
      lget(tI); pushLen(); op(0xad, 0x5a); // i64.extend_i32_u ; i64.ge_u
      ifTrap(3, line);
    }

    function intLit(e) { return e.kind === 'int' ? e.value : null; }

    // Pushes the zero/null value of a wasm value type (used for the unused half of a result).
    function defaultValue(v) {
      if (v[0] === I64) i64c(0);
      else if (v[0] === F64) { op(0x44); append(c, f64bytes(0)); }
      else if (v[0] === I32) i32c(0);
      else { op(0xd0); append(c, v.slice(1)); }
    }

    // Static interval analysis: rng(e) is [lo, hi] (BigInt) when the value of the
    // Int expression e is statically known to lie in that interval, else null.
    // It is used to drop overflow / division checks that can never fire.
    const lrange = new Map(); // immutable local id -> [lo, hi]
    const fits = (lo, hi) => (lo >= MIN_I64 && hi <= MAX_I64 ? [lo, hi] : null);
    const bmin = (...v) => v.reduce((a, b) => (b < a ? b : a));
    const bmax = (...v) => v.reduce((a, b) => (b > a ? b : a));
    function rng(e) {
      if (e._r === undefined) e._r = rng1(e);
      return e._r;
    }
    function rng1(e) {
      switch (e.kind) {
        case 'int': return [e.value, e.value];
        case 'ident':
          if (!e.sym) return null;
          return e.sym.k === 'local' ? (lrange.get(e.sym.id) ?? null) : rng(e.sym.value);
        case 'index': return e.e.ty && e.e.ty.k === 'str' ? [0n, 255n] : null;
        case 'call': return e.ck === 'builtin' && e.bname === 'len' ? [0n, 0x7fffffffn] : null;
        case 'unary': {
          if (e.op !== '-' || e.ty.k !== 'int') return null;
          const a = rng(e.e);
          return a && a[0] > MIN_I64 ? [-a[1], -a[0]] : null;
        }
        case 'binary': {
          if (e.opty !== 'int') return null;
          const a = rng(e.l), b = rng(e.r);
          switch (e.op) {
            case '+': return a && b ? fits(a[0] + b[0], a[1] + b[1]) : null;
            case '-': return a && b ? fits(a[0] - b[1], a[1] - b[0]) : null;
            case '*': {
              if (!a || !b) return null;
              const p = [a[0] * b[0], a[0] * b[1], a[1] * b[0], a[1] * b[1]];
              return fits(bmin(...p), bmax(...p));
            }
            case '&': {
              let hi = null;
              if (a && a[0] >= 0n) hi = a[1];
              if (b && b[0] >= 0n) hi = hi === null ? b[1] : bmin(hi, b[1]);
              return hi === null ? null : [0n, hi];
            }
            case '%': {
              if (!b || (b[0] <= 0n && b[1] >= 0n)) return null;
              const m = bmax(b[0] < 0n ? -b[0] : b[0], b[1] < 0n ? -b[1] : b[1]) - 1n;
              return [a && a[0] >= 0n ? 0n : -m, a && a[1] <= 0n ? 0n : m];
            }
            case '/': {
              if (!b || b[0] !== b[1] || b[0] <= 0n) return null;
              return a ? [a[0] / b[0], a[1] / b[0]] : [MIN_I64 / b[0], MAX_I64 / b[0]];
            }
            case '>>': {
              if (!b || b[0] !== b[1] || b[0] < 0n || b[0] > 63n) return null;
              return a ? [a[0] >> b[0], a[1] >> b[0]] : [MIN_I64 >> b[0], MAX_I64 >> b[0]];
            }
          }
          return null;
        }
      }
      return null;
    }

    function arith(opc, l, r, line) {
      // l and r are thunks that emit the operands. opc in '+','-','*'
      xyz();
      l(); r();
      if (opc === '*') {
        lset(Y); lset(X);
        // fast path: both operands fit in 32 bits (signed) -> product cannot overflow
        lget(X); i64c(0x80000000n); op(0x7c); lget(Y); i64c(0x80000000n); op(0x7c); op(0x84); i64c(32); op(0x88, 0x50);
        op(0x04, I64);
        lget(X); lget(Y); op(0x7e);
        op(0x05);
        lget(X); lget(Y); i32c(line); callIdx(mulSlowFn());
        op(0x0b);
        return;
      }
      lset(Y); lset(X);
      lget(X); lget(Y); op(opc === '+' ? 0x7c : 0x7d); ltee(R);
      // add: overflow iff ((x ^ r) & (y ^ r)) < 0 ; sub: iff ((x ^ y) & (x ^ r)) < 0
      lget(X); op(0x85);
      if (opc === '+') { lget(R); lget(Y); op(0x85); } else { lget(X); lget(Y); op(0x85); }
      op(0x83); i64c(0); op(0x53);
      ifTrap(1, line);
      lget(R);
    }

    // x (+|-) y where the result is known to move in one direction relative to
    // operand `base` (X0 = left, Y0 = right): `up` means result >= base unless it wrapped.
    const X0 = 0, Y0 = 1;
    function arithSign(opc, l, r, base, up, line) {
      xyz();
      l(); r(); lset(Y); lset(X);
      lget(X); lget(Y); op(opc === '+' ? 0x7c : 0x7d); ltee(R);
      lget(base === X0 ? X : Y);
      op(up ? 0x53 : 0x55);
      ifTrap(1, line);
      lget(R);
    }

    function arithConst(opc, l, k, line) {
      // x (+|-) constant: a single comparison detects overflow.
      xyz();
      l(); ltee(X); i64c(k); op(opc === '+' ? 0x7c : 0x7d); ltee(R);
      lget(X);
      const up = (opc === '+') === (k >= 0n); // result should not be below x
      op(up ? 0x53 : 0x55); // r < x  /  r > x  => overflow
      ifTrap(1, line);
      lget(R);
    }

    function binaryInt(o, e) {
      const line = e.lineEncoded !== undefined ? e.lineEncoded : LN(e.pos);
      const L = () => expr(e.l), Rr = () => expr(e.r);
      const k = intLit(e.r);
      switch (o) {
        case '+': case '-': case '*':
          if (e.kind === 'binary' && rng(e)) { // proven not to overflow
            L(); Rr(); op({ '+': 0x7c, '-': 0x7d, '*': 0x7e }[o]);
            return;
          }
          if (o !== '*' && k === null && e.kind === 'binary') {
            // If the sign of one operand is known, one comparison detects overflow.
            const ra = rng(e.l), rb = rng(e.r);
            if (rb && rb[0] >= 0n) return arithSign(o, L, Rr, X0, o === '+', line);
            if (rb && rb[1] <= 0n) return arithSign(o, L, Rr, X0, o !== '+', line);
            if (o === '+' && ra && ra[0] >= 0n) return arithSign(o, L, Rr, Y0, true, line);
            if (o === '+' && ra && ra[1] <= 0n) return arithSign(o, L, Rr, Y0, false, line);
          }
          if (o === '*') arith('*', L, Rr, line);
          else if (k !== null) { if (k === 0n) L(); else arithConst(o, L, k, line); } else arith(o, L, Rr, line);
          return;
        case '/': case '%': {
          const opc = o === '/' ? 0x7f : 0x81;
          const ra = e.kind === 'binary' ? rng(e.l) : null, rb = e.kind === 'binary' ? rng(e.r) : (k !== null ? [k, k] : null);
          const nonZero = rb && (rb[0] > 0n || rb[1] < 0n);
          const noOverflow = o === '%' || (rb && (rb[0] > -1n || rb[1] < -1n)) || (ra && ra[0] > MIN_I64);
          if (nonZero && noOverflow) { L(); Rr(); op(opc); return; }
          xyz();
          L(); Rr(); lset(Y); lset(X);
          if (!nonZero) { lget(Y); op(0x50); ifTrap(2, line); }
          if (!noOverflow) {
            lget(Y); i64c(-1); op(0x51); lget(X); i64c(MIN_I64); op(0x51); op(0x71); ifTrap(1, line);
          }
          lget(X); lget(Y); op(opc);
          return;
        }
        case '+%': L(); Rr(); op(0x7c); return;
        case '-%': L(); Rr(); op(0x7d); return;
        case '*%': L(); Rr(); op(0x7e); return;
        case '&': L(); Rr(); op(0x83); return;
        case '|': L(); Rr(); op(0x84); return;
        case '^': L(); Rr(); op(0x85); return;
        case '<<': case '>>': {
          const opc = o === '<<' ? 0x86 : 0x87;
          if (k !== null && k >= 0n && k < 64n) { L(); i64c(k); op(opc); return; }
          xyz();
          L(); Rr(); ltee(Y); i64c(64); op(0x5a); ifTrap(7, line);
          lget(Y); op(opc);
          return;
        }
        case '==': L(); Rr(); op(0x51); return;
        case '!=': L(); Rr(); op(0x52); return;
        case '<': L(); Rr(); op(0x53); return;
        case '>': L(); Rr(); op(0x55); return;
        case '<=': L(); Rr(); op(0x57); return;
        case '>=': L(); Rr(); op(0x59); return;
      }
      throw new Error('int op ' + o);
    }

    // Emits `value (op) rhs` for compound assignment, with `value` already emitted by `l`.
    function compound(o, ty, l, rhs, line) {
      if (ty === 'int') {
        const fake = { lineEncoded: line, l: { thunk: l }, r: rhs };
        binaryInt(o, fake);
      } else if (ty === 'float') {
        l(); expr(rhs); op({ '+': 0xa0, '-': 0xa1, '*': 0xa2, '/': 0xa3 }[o]);
      } else {
        l(); expr(rhs); callFn('__str_concat');
      }
    }

    // ---- loop-invariant checked arithmetic ---------------------------------
    // `i * n + k` inside a loop that changes neither i, n nor k is computed once
    // before the loop with wrapping arithmetic plus an "overflowed" flag. Inside
    // the loop only the flag is tested, so the trap still happens exactly where
    // (and only if) the original expression would have been evaluated.
    function eachChild(e, f) {
      switch (e.kind) {
        case 'unary': case 'some': case 'try': f(e.e); break;
        case 'binary': f(e.l); f(e.r); break;
        case 'call': if (e.ck === 'closure') f(e.callee); for (const a of e.args) f(a.value); break;
        case 'index': f(e.e); f(e.idx); break;
        case 'field': if (e.fk === 'field') f(e.e); break;
        case 'array': for (const x of e.elems) f(x); break;
        case 'repeat': f(e.value); f(e.count); break;
      }
    }
    function eachStmt(stmts, onStmt, onExpr) {
      for (const s of stmts) {
        onStmt(s);
        switch (s.kind) {
          case 'let': onExpr(s.init); break;
          case 'assign': onExpr(s.target); onExpr(s.value); break;
          case 'if': onExpr(s.cond); eachStmt(s.then, onStmt, onExpr); if (s.else) eachStmt(s.else, onStmt, onExpr); break;
          case 'while': onExpr(s.cond); eachStmt(s.body, onStmt, onExpr); break;
          case 'for': onExpr(s.from); onExpr(s.to); eachStmt(s.body, onStmt, onExpr); break;
          case 'forin': onExpr(s.iter); eachStmt(s.body, onStmt, onExpr); break;
          case 'return': if (s.value) onExpr(s.value); break;
          case 'expr': onExpr(s.expr); break;
          case 'match': onExpr(s.subject); for (const a of s.arms) eachStmt(a.body, onStmt, onExpr); break;
        }
      }
    }
    function hoistInvariants(stmts, cond, loopLocal) {
      const changed = new Set();
      if (loopLocal !== null) changed.add(loopLocal);
      eachStmt(stmts, (s) => {
        if (s.kind === 'let' || s.kind === 'for' || s.kind === 'forin') changed.add(s.local);
        else if (s.kind === 'assign' && s.target.kind === 'ident') changed.add(s.target.sym.id);
        else if (s.kind === 'match') for (const a of s.arms) for (const l of a.locals || []) if (l !== null) changed.add(l);
      }, () => {});
      const inv = (e) => {
        if (e.hoisted || e.kind === 'int') return true;
        if (e.kind === 'ident') return e.ty.k === 'int' && (e.sym.k === 'const' || !changed.has(e.sym.id));
        if (e.kind === 'binary' && e.opty === 'int' && (e.op === '+' || e.op === '-' || e.op === '*')) return inv(e.l) && inv(e.r);
        return false;
      };
      const visit = (e) => {
        if (e.hoisted) return;
        if (e.kind === 'binary' && inv(e)) {
          if (!rng(e)) {
            const V = tmp([I64]), F = tmp([I32]);
            i32c(0); lset(F);
            noTrap(e, F); lset(V);
            e.hoisted = { V, F };
          }
          return;
        }
        eachChild(e, visit);
      };
      if (cond) visit(cond);
      eachStmt(stmts, () => {}, visit);
    }
    // Emits the value of invariant expression e without trapping; overflow is OR-ed into flag F.
    function noTrap(e, F) {
      if (e.hoisted) { lget(F); lget(e.hoisted.F); op(0x72); lset(F); lget(e.hoisted.V); return; }
      if (e.kind !== 'binary') { expr(e); return; }
      noTrap(e.l, F); noTrap(e.r, F);
      if (rng(e)) { op({ '+': 0x7c, '-': 0x7d, '*': 0x7e }[e.op]); return; }
      xyz();
      lset(Y); lset(X);
      if (e.op === '*') {
        lget(F); lget(X); lget(Y); callIdx(mulOvfFn()); op(0x72); lset(F);
        lget(X); lget(Y); op(0x7e);
        return;
      }
      lget(X); lget(Y); op(e.op === '+' ? 0x7c : 0x7d); lset(R);
      lget(F);
      lget(X); lget(R); op(0x85);
      if (e.op === '+') { lget(Y); lget(R); op(0x85); } else { lget(X); lget(Y); op(0x85); }
      op(0x83); i64c(0); op(0x53);
      op(0x72); lset(F);
      lget(R);
    }

    function expr(e) {
      if (e.thunk) { e.thunk(); return; }
      const line = LN(e.pos);
      if (e.hoisted) { lget(e.hoisted.F); ifTrap(1, line); lget(e.hoisted.V); return; }
      switch (e.kind) {
        case 'int': i64c(e.value); return;
        case 'float': op(0x44); append(c, f64bytes(e.value)); return;
        case 'bool': i32c(e.value ? 1 : 0); return;
        case 'str': op(0x23); u(strGlobal(e.bytes)); return;
        case 'none': op(0xd0); append(c, heapIdx(e.ty)); return;
        case 'some':
          expr(e.e);
          if (!isRef(e.ty.inner)) gc(0x00, boxIdx(e.ty.inner));
          return;
        case 'ident':
          if (e.sym.k === 'local') lget(lmap[e.sym.id]);
          else if (e.sym.k === 'fn') { op(0x23); u(fnRefGlobal(e.sym.name)); }
          else expr(e.sym.value);
          return;
        case 'lambda': {
          const lam = e.lam;
          const sig = closSig(e.ty);
          const n = lambdaCount++;
          // closure type for this function: code pointer + captured values
          const envType = newType('env:' + n, () => {
            const out = [0x4f, 0x01, ...uleb(sig.base), 0x5f, ...uleb(lam.captures.length + 1), ...refType(sig.ft), 0x00];
            for (const cap of lam.captures) out.push(...vt(lam.locals[cap.inner]), 0x00);
            return out;
          });
          const fidx = helper('lambda:' + n, () => genFn(lam, { sig, type: envType }));
          funcRefs.add(fidx);
          op(0xd2); u(fidx);
          for (const cap of lam.captures) lget(lmap[cap.outer]);
          gc(0x00, envType);
          return;
        }
        case 'field':
          if (e.fk === 'variant') {
            if (enums.get(e.enumName).plain) i32c(e.tag);
            else { op(0x23); u(variantGlobal(e.enumName, e.tag)); }
            return;
          }
          expr(e.e);
          gc(0x02, structIdx(e.structName), e.index);
          return;
        case 'index': {
          const tI = tmp([I64]);
          if (e.e.ty.k === 'str') {
            const tS = tmp(refType(STR));
            expr(e.e); lset(tS); expr(e.idx); lset(tI);
            boundsCheck(tI, () => { lget(tS); gc(0x0f); }, line);
            lget(tS); lget(tI); op(0xa7); gc(0x0d, STR); op(0xad);
            return;
          }
          const elem = e.e.ty.elem;
          const L = listIdx(elem), A = arrayIdx(elem);
          const tA = tmp(refType(L));
          expr(e.e); lset(tA); expr(e.idx); lset(tI);
          boundsCheck(tI, () => { lget(tA); gc(0x02, L, 1); }, line);
          lget(tA); gc(0x02, L, 0); lget(tI); op(0xa7); gc(getOp(elem), A);
          return;
        }
        case 'array': {
          const elem = e.ty.elem;
          if (e.elems.length > 10000) { // engines limit array.new_fixed: fill a default array instead
            const A = arrayIdx(elem);
            const t = tmp(refType(A));
            i32c(e.elems.length); gc(0x07, A); lset(t);
            e.elems.forEach((el, i) => { lget(t); i32c(i); expr(el); gc(0x0e, A); });
            lget(t); i32c(e.elems.length);
            gc(0x00, listIdx(elem));
            return;
          }
          for (const el of e.elems) expr(el);
          gc(0x08, arrayIdx(elem), e.elems.length);
          i32c(e.elems.length);
          gc(0x00, listIdx(elem));
          return;
        }
        case 'repeat': {
          const elem = e.ty.elem;
          const tN = tmp([I64]);
          expr(e.value);
          expr(e.count); ltee(tN); i64c(0x7ffffff0n); op(0x56); ifTrap(8, line); // n (unsigned) > max  (also catches negatives)
          lget(tN); op(0xa7); gc(0x06, arrayIdx(elem));
          lget(tN); op(0xa7);
          gc(0x00, listIdx(elem));
          return;
        }
        case 'unary':
          if (e.op === '!') { expr(e.e); op(0x45); return; }
          if (e.ty.k === 'float') { expr(e.e); op(0x9a); return; }
          if (rng(e)) { i64c(0); expr(e.e); op(0x7d); return; }
          xyz();
          expr(e.e); ltee(X); i64c(MIN_I64); op(0x51); ifTrap(1, line);
          i64c(0); lget(X); op(0x7d);
          return;
        case 'binary': return binary(e);
        case 'call': return call(e);
        case 'try': {
          const rt = e.e.ty;
          const Rs = resIdx(rt.inner), Rd = resIdx(f.ret.inner);
          const t = tmp(vt(rt));
          expr(e.e); ltee(t); gc(0x02, Rs, 0); op(0xd1, 0x45);
          op(0x04, 0x40);
          if (Rs === Rd) lget(t);
          else { lget(t); gc(0x02, Rs, 0); defaultValue(vt(f.ret.inner)); gc(0x00, Rd); }
          op(0x0f);
          op(0x0b);
          lget(t); gc(0x02, Rs, 1);
          return;
        }
      }
      throw new Error('codegen: unknown expr ' + e.kind);
    }

    function binary(e) {
      const o = e.op;
      if (o === '&&') { expr(e.l); op(0x04, I32); expr(e.r); op(0x05); i32c(0); op(0x0b); return; }
      if (o === '||') { expr(e.l); op(0x04, I32); i32c(1); op(0x05); expr(e.r); op(0x0b); return; }
      if (o === '??') {
        const ot = e.l.ty;
        const t = tmp(vt(ot));
        expr(e.l); ltee(t); op(0xd1);
        op(0x04); append(c, vt(e.ty));
        expr(e.r);
        op(0x05);
        lget(t);
        if (!isRef(ot.inner)) gc(0x02, boxIdx(ot.inner), 0);
        op(0x0b);
        return;
      }
      switch (e.opty) {
        case 'int': return binaryInt(o, e);
        case 'float': {
          expr(e.l); expr(e.r);
          op({ '+': 0xa0, '-': 0xa1, '*': 0xa2, '/': 0xa3, '==': 0x61, '!=': 0x62, '<': 0x63, '>': 0x64, '<=': 0x65, '>=': 0x66 }[o]);
          return;
        }
        case 'bool': case 'enum':
          expr(e.l); expr(e.r); op(o === '==' ? 0x46 : 0x47);
          return;
        case 'str':
          expr(e.l); expr(e.r);
          if (o === '+') callFn('__str_concat');
          else { callFn('__str_eq'); if (o === '!=') op(0x45); }
          return;
      }
      throw new Error('codegen: binary ' + o + ' on ' + e.opty);
    }

    const wrap = (a) => { expr(a.value); op(0xa7); }; // Int argument -> i32
    function call(e) {
      const line = LN(e.pos);
      const args = e.args;
      switch (e.ck) {
        case 'fn':
          for (const a of args) expr(a.value);
          callFn(e.fname);
          if (e.ty.k === 'never') op(0x00);
          return;
        case 'closure': {
          const sig = closSig(e.callee.ty);
          const t = tmp(refType(sig.base));
          expr(e.callee); ltee(t);
          for (const a of args) expr(a.value);
          lget(t); gc(0x02, sig.base, 0);
          op(0x14); u(sig.ft); // call_ref
          return;
        }
        case 'struct':
          for (const a of args) expr(a.value);
          gc(0x00, structIdx(e.structName));
          return;
        case 'variant':
          i32c(e.tag);
          for (const a of args) expr(a.value);
          gc(0x00, variantIdx(e.enumName, e.tag));
          return;
        case 'conv':
          switch (e.conv) {
            case 'i2f': expr(args[0].value); op(0xb9); return;
            case 'f2i': {
              const t = tmp([F64]);
              expr(args[0].value); ltee(t); op(0x44); append(c, f64bytes(-9223372036854775808)); op(0x66);
              lget(t); op(0x44); append(c, f64bytes(9223372036854775808)); op(0x63);
              op(0x71, 0x45); ifTrap(9, line);
              lget(t); op(0xb0);
              return;
            }
            case 'i2s': expr(args[0].value); callFn('__int_to_str'); return;
            case 'f2s': expr(args[0].value); callFn('__float_to_str'); return;
            case 'b2s': expr(args[0].value); callFn('__bool_to_str'); return;
          }
          break;
        case 'builtin':
          switch (e.bname) {
            case 'len': {
              const t = args[0].value.ty;
              expr(args[0].value);
              if (t.k === 'str') gc(0x0f); else gc(0x02, listIdx(t.elem), 1);
              op(0xad);
              return;
            }
            case 'push': expr(args[0].value); expr(args[1].value); callIdx(pushFn(args[0].value.ty.elem)); return;
            case 'pop': expr(args[0].value); i32c(line); callIdx(popFn(args[0].value.ty.elem)); return;
            case 'ok':
              op(0xd0); append(c, sleb(STR)); expr(args[0].value); gc(0x00, resIdx(e.ty.inner));
              return;
            case 'err':
              expr(args[0].value); defaultValue(vt(e.ty.inner)); gc(0x00, resIdx(e.ty.inner));
              return;
            case 'unwrap': {
              const ot = args[0].value.ty;
              const t = tmp(vt(ot));
              if (ot.k === 'res') {
                const Rs = resIdx(ot.inner);
                expr(args[0].value); ltee(t); gc(0x02, Rs, 0); op(0xd1, 0x45);
                op(0x04, 0x40); lget(t); gc(0x02, Rs, 0); callFn('__panic_store'); trap(6, line); op(0x0b);
                lget(t); gc(0x02, Rs, 1);
                return;
              }
              expr(args[0].value); ltee(t); op(0xd1); ifTrap(5, line);
              lget(t);
              if (!isRef(ot.inner)) gc(0x02, boxIdx(ot.inner), 0);
              return;
            }
            case 'panic': expr(args[0].value); callFn('__panic_store'); trap(6, line); return;
            case 'exit': wrap(args[0]); callIdx(importIdx.proc_exit); op(0x00); return;
            case 'assert':
              expr(args[0].value); op(0x45, 0x04, 0x40);
              expr(args[1].value); callFn('__panic_store'); trap(6, line);
              op(0x0b);
              return;
            case 'sqrt': expr(args[0].value); op(0x9f); return;
            case 'floor': expr(args[0].value); op(0x9c); return;
            case 'ceil': expr(args[0].value); op(0x9b); return;
          }
          break;
        case 'intr':
          switch (e.bname) {
            case '__str_new': {
              const t = tmp([I64]);
              expr(args[0].value); ltee(t); i64c(0x7ffffff0n); op(0x56); ifTrap(8, line);
              lget(t); op(0xa7); gc(0x07, STR);
              return;
            }
            case '__str_set': expr(args[0].value); wrap(args[1]); wrap(args[2]); gc(0x0e, STR); return;
            case '__str_copy':
              expr(args[0].value); wrap(args[1]); expr(args[2].value); wrap(args[3]); wrap(args[4]);
              gc(0x11, STR, STR);
              return;
            case '__mem8': wrap(args[0]); wrap(args[1]); op(0x3a, 0, 0); return;
            case '__mem32': wrap(args[0]); wrap(args[1]); op(0x36, 2, 0); return;
            case '__load8': wrap(args[0]); op(0x2d, 0, 0, 0xad); return;
            case '__load32': wrap(args[0]); op(0x28, 2, 0, 0xad); return;
            case '__load64': wrap(args[0]); op(0x29, 3, 0); return;
            case '__f64_bits': expr(args[0].value); op(0xbd); return;
            case '__fd_write': case '__fd_read': case '__ffd_write': case '__ffd_read':
              for (const a of args) wrap(a);
              callIdx(e.bname.endsWith('write') ? importIdx.fd_write : importIdx.fd_read);
              op(0xad);
              return;
            case '__path_open': // (path_ptr, path_len, oflags, rights) -> errno; new fd is stored at memory[12]
              i32c(3); i32c(0); wrap(args[0]); wrap(args[1]); wrap(args[2]); expr(args[3].value); expr(args[3].value); i32c(0); i32c(12);
              callIdx(importIdx.path_open); op(0xad);
              return;
            case '__fd_close': wrap(args[0]); callIdx(importIdx.fd_close); op(0xad); return;
            case '__args_sizes': wrap(args[0]); wrap(args[1]); callIdx(importIdx.args_sizes); op(0xad); return;
            case '__args_get': wrap(args[0]); wrap(args[1]); callIdx(importIdx.args_get); op(0xad); return;
            case '__random': wrap(args[0]); wrap(args[1]); callIdx(importIdx.random); op(0xad); return;
            case '__clock':
              i32c(1); i64c(1); wrap(args[0]); callIdx(importIdx.clock); op(0xad);
              return;
          }
          break;
      }
      throw new Error('codegen: unknown call kind ' + e.ck + ' ' + (e.bname || e.conv || ''));
    }

    function block(stmts) { for (const s of stmts) { stmt(s); } }

    function stmt(s) {
      const line = LN(s.pos);
      switch (s.kind) {
        case 'let':
          expr(s.init);
          if (s.init.ty.k === 'never') return;
          if (!s.mut && s.init.ty.k === 'int' && rng(s.init)) lrange.set(s.local, rng(s.init));
          if (s.name === '_') op(0x1a); else lset(lmap[s.local]);
          return;
        case 'assign': {
          const t = s.target;
          if (t.kind === 'ident') {
            const li = lmap[t.sym.id];
            if (s.op === '=') expr(s.value);
            else compound(s.op[0], s.opty, () => lget(li), s.value, line);
            lset(li);
            return;
          }
          if (t.kind === 'field') {
            const S = structIdx(t.structName);
            if (s.op === '=') { expr(t.e); expr(s.value); gc(0x05, S, t.index); return; }
            const tS = tmp(refType(S));
            expr(t.e); ltee(tS);
            compound(s.op[0], s.opty, () => { lget(tS); gc(0x02, S, t.index); }, s.value, line);
            gc(0x05, S, t.index);
            return;
          }
          // index assignment
          const elem = t.e.ty.elem;
          const L = listIdx(elem), A = arrayIdx(elem);
          const tA = tmp(refType(L)), tI = tmp([I64]);
          expr(t.e); lset(tA); expr(t.idx); lset(tI);
          if (s.op === '=') {
            const tV = tmp(vt(elem));
            expr(s.value); lset(tV);
            boundsCheck(tI, () => { lget(tA); gc(0x02, L, 1); }, line);
            lget(tA); gc(0x02, L, 0); lget(tI); op(0xa7); lget(tV); gc(0x0e, A);
            return;
          }
          const tV = tmp(vt(elem));
          compound(s.op[0], s.opty, () => {
            boundsCheck(tI, () => { lget(tA); gc(0x02, L, 1); }, line);
            lget(tA); gc(0x02, L, 0); lget(tI); op(0xa7); gc(getOp(elem), A);
          }, s.value, line);
          lset(tV);
          // re-check: the right-hand side may have changed the array's length
          boundsCheck(tI, () => { lget(tA); gc(0x02, L, 1); }, line);
          lget(tA); gc(0x02, L, 0); lget(tI); op(0xa7); lget(tV); gc(0x0e, A);
          return;
        }
        case 'if':
          expr(s.cond);
          op(0x04, 0x40); depth++;
          block(s.then);
          if (s.else) { op(0x05); block(s.else); }
          op(0x0b); depth--;
          return;
        case 'while':
          hoistInvariants(s.body, s.cond, null);
          op(0x02, 0x40); depth++;
          op(0x03, 0x40); depth++;
          loopStack.push({ brk: depth - 1, cont: depth });
          if (!(s.cond.kind === 'bool' && s.cond.value)) { expr(s.cond); op(0x45, 0x0d, 1); }
          block(s.body);
          op(0x0c, 0);
          loopStack.pop();
          op(0x0b); depth--;
          op(0x0b); depth--;
          return;
        case 'for': {
          const i = lmap[s.local];
          const end = tmp([I64]);
          expr(s.from); lset(i);
          expr(s.to); lset(end);
          { // inside the body: from <= i < to, so i never exceeds MAX - 1
            const lo = rng(s.from)?.[0] ?? MIN_I64, hi = (rng(s.to)?.[1] ?? MAX_I64) - 1n;
            if (lo <= hi) lrange.set(s.local, [lo, hi]);
          }
          hoistInvariants(s.body, null, s.local);
          op(0x02, 0x40); depth++;
          op(0x03, 0x40); depth++;
          lget(i); lget(end); op(0x59, 0x0d, 1); // i >= end -> exit
          op(0x02, 0x40); depth++;
          loopStack.push({ brk: depth - 2, cont: depth });
          block(s.body);
          loopStack.pop();
          op(0x0b); depth--;
          lget(i); i64c(1); op(0x7c); lset(i); // cannot overflow: i < end
          op(0x0c, 0);
          op(0x0b); depth--;
          op(0x0b); depth--;
          return;
        }
        case 'forin': {
          const elem = s.iter.ty.elem;
          const L = listIdx(elem), A = arrayIdx(elem);
          const x = lmap[s.local];
          const tA = tmp(refType(L)), tI = tmp([I32]);
          expr(s.iter); lset(tA);
          hoistInvariants(s.body, null, s.local);
          op(0x02, 0x40); depth++;
          op(0x03, 0x40); depth++;
          lget(tI); lget(tA); gc(0x02, L, 1); op(0x4f, 0x0d, 1); // idx >= len -> exit (len re-read each iteration)
          lget(tA); gc(0x02, L, 0); lget(tI); gc(getOp(elem), A); lset(x);
          op(0x02, 0x40); depth++;
          loopStack.push({ brk: depth - 2, cont: depth });
          block(s.body);
          loopStack.pop();
          op(0x0b); depth--;
          lget(tI); i32c(1); op(0x6a); lset(tI);
          op(0x0c, 0);
          op(0x0b); depth--;
          op(0x0b); depth--;
          // reset hidden index so the loop works again if re-entered (e.g. nested in another loop)
          i32c(0); lset(tI);
          return;
        }
        case 'return':
          if (s.value) expr(s.value);
          op(0x0f);
          return;
        case 'break': { const l = loopStack[loopStack.length - 1]; op(0x0c); u(depth - l.brk); return; }
        case 'continue': { const l = loopStack[loopStack.length - 1]; op(0x0c); u(depth - l.cont); return; }
        case 'expr':
          expr(s.expr);
          return;
        case 'match': return match(s);
      }
      throw new Error('codegen: unknown stmt ' + s.kind);
    }

    function match(s) {
      const st = s.subject.ty;
      const subj = tmp(vt(st));
      expr(s.subject); lset(subj);
      op(0x02, 0x40); depth++; // $done
      const done = depth;
      if (s.mk === 'res') {
        const Rs = resIdx(st.inner);
        for (const a of s.arms) {
          if (a.pat.k === 'wild') { block(a.body); continue; }
          op(0x02, 0x40); depth++;
          lget(subj); gc(0x02, Rs, 0); op(0xd1);
          if (a.pat.k === 'ok') op(0x45);
          op(0x0d, 0); // skip arm
          if (a.locals[0] !== null) { lget(subj); gc(0x02, Rs, a.pat.k === 'ok' ? 1 : 0); lset(lmap[a.locals[0]]); }
          block(a.body);
          op(0x0c); u(depth - done);
          op(0x0b); depth--;
        }
      } else if (s.mk === 'opt') {
        for (const a of s.arms) {
          if (a.pat.k === 'wild') { block(a.body); continue; }
          op(0x02, 0x40); depth++;
          lget(subj); op(0xd1);
          if (a.pat.k === 'none') op(0x45);
          op(0x0d, 0); // skip arm
          if (a.pat.k === 'some' && a.locals[0] !== null) {
            lget(subj);
            if (!isRef(st.inner)) gc(0x02, boxIdx(st.inner), 0);
            lset(lmap[a.locals[0]]);
          }
          block(a.body);
          op(0x0c); u(depth - done);
          op(0x0b); depth--;
        }
      } else {
        const en = enums.get(s.enumName);
        let tag = subj;
        if (s.mk === 'enum') {
          tag = tmp([I32]);
          lget(subj); gc(0x02, enumBase(en.name), 0); lset(tag);
        }
        for (const a of s.arms) {
          if (a.pat.k === 'wild') { block(a.body); continue; }
          op(0x02, 0x40); depth++;
          lget(tag); i32c(a.tag); op(0x47, 0x0d, 0);
          const fields = en.variants[a.tag].fields;
          if (fields.length && a.locals.some((l) => l !== null)) {
            const V = variantIdx(en.name, a.tag);
            const tv = tmp(refType(V));
            lget(subj); c.push(0xfb, 0x16); append(c, sleb(V)); lset(tv);
            a.locals.forEach((l, i) => {
              if (l === null) return;
              lget(tv); gc(0x02, V, i + 1); lset(lmap[l]);
            });
          }
          block(a.body);
          op(0x0c); u(depth - done);
          op(0x0b); depth--;
        }
      }
      op(0x0b); depth--;
    }

    if (env && f.captures.length) { // load captured values from the closure into locals
      const te = tmp(refType(env.type));
      lget(0); c.push(0xfb, 0x16); append(c, sleb(env.type)); lset(te);
      f.captures.forEach((cap, k) => { lget(te); gc(0x02, env.type, k + 1); lset(lmap[cap.inner]); });
    }
    block(f.decl.body);
    if (f.ret.k !== 'unit') op(0x00); // all paths return (checked); keeps the validator happy
    op(0x0b);
    if (nWasmParams + extra.length > 50000) throw Object.assign(new Error('too many locals'), { inkTooBig: f.name });
    const res = { name: f.name, locals: extra, body: c };
    if (env) res.gcType = env.sig.ft;
    else res.type = ftype(f.params.map((p) => vt(p.ty)), f.ret.k === 'unit' ? [] : [vt(f.ret)]);
    return res;
  }

  live.forEach((f, i) => { funcs[i] = genFn(f); });

  // String-literal initializer (start function).
  let startIdx = -1;
  if (constGlobals.length) {
    const b = [];
    constGlobals.forEach((g, i) => { append(b, g.init); b.push(0x24, ...uleb(2 + i)); });
    b.push(0x0b);
    startIdx = imports.length + funcs.length;
    funcs.push({ name: '__init', type: ftype([], []), locals: [], body: b });
  }

  // --- assemble module ---
  const out = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];
  const nGC = gcTypes.length;
  { // type section
    const s = [...uleb(1 + funcTypes.length), 0x4e, ...uleb(nGC)];
    for (const t of gcTypes) append(s, t);
    for (const t of funcTypes) append(s, t);
    append(out, section(1, s));
  }
  if (imports.length) {
    const s = [...uleb(imports.length)];
    for (const im of imports) s.push(...name(im.mod), ...name(im.name), 0x00, ...uleb(nGC + im.type));
    append(out, section(2, s));
  }
  { // function section
    const s = [...uleb(funcs.length)];
    for (const f of funcs) s.push(...uleb(f.gcType !== undefined ? f.gcType : nGC + f.type));
    append(out, section(3, s));
  }
  append(out, section(5, [1, 0x01, 1, 1])); // memory: exactly 1 page
  { // globals
    const s = [...uleb(2 + constGlobals.length)];
    s.push(I32, 1, 0x41, 0, 0x0b, I32, 1, 0x41, 0, 0x0b);
    for (const g of constGlobals) s.push(...g.type, 1, 0xd0, ...g.heap, 0x0b);
    append(out, section(6, s));
  }
  const exportsList = [];
  { // exports
    const ex = [];
    ex.push([...name('memory'), 0x02, 0]);
    ex.push([...name('__trap_kind'), 0x03, G_TRAP_KIND]);
    ex.push([...name('__trap_line'), 0x03, G_TRAP_LINE]);
    for (const f of live) {
      if (f.prelude) continue;
      if (f.name === 'main') { ex.push([...name('_start'), 0x00, ...uleb(fnIndex.get('main'))]); exportsList.push('_start'); }
      else if (f.pub) { ex.push([...name(f.name), 0x00, ...uleb(fnIndex.get(f.name))]); exportsList.push(f.name); }
    }
    const s = [...uleb(ex.length)];
    for (const e of ex) append(s, e);
    append(out, section(7, s));
  }
  if (startIdx >= 0) append(out, section(8, uleb(startIdx)));
  if (funcRefs.size) { // declarative element segment: makes ref.func legal for these functions
    const s = [1, 0x03, 0x00, ...uleb(funcRefs.size)];
    for (const i of funcRefs) s.push(...uleb(i));
    append(out, section(9, s));
  }
  if (dataSegs.length) append(out, section(12, [1]));
  { // code
    const s = [...uleb(funcs.length)];
    for (const f of funcs) {
      const body = [...uleb(f.locals.length)];
      for (const l of f.locals) body.push(1, ...l);
      append(body, f.body);
      append(s, uleb(body.length));
      append(s, body);
    }
    append(out, section(10, s));
  }
  if (dataSegs.length) { // passive data segments
    const s = [1, 0x01, ...uleb(dataLen)];
    for (const bytes of dataSegs) append(s, bytes);
    append(out, section(11, s));
  }
  { // name section (function names -> readable stack traces)
    const sub = [...uleb(imports.length + funcs.length)];
    imports.forEach((im, i) => sub.push(...uleb(i), ...name(im.name)));
    funcs.forEach((f, i) => sub.push(...uleb(imports.length + i), ...name(f.name)));
    const s = [...name('name'), 1, ...uleb(sub.length)];
    append(s, sub);
    append(out, section(0, s));
  }

  const capabilities = [];
  if (intr.has('__fd_write') || intr.has('__fd_read')) capabilities.push('io');
  if (intr.has('__path_open')) capabilities.push('fs');
  if (intr.has('__clock')) capabilities.push('time');
  if (intr.has('__args_sizes') || intr.has('__exit')) capabilities.push('env');
  if (intr.has('__random')) capabilities.push('rand');
  // Metadata for the host: declared capabilities and source file names (for trap locations).
  for (const [sec, text] of [['ink.caps', capabilities.join(',')], ['ink.files', JSON.stringify(files)]]) {
    const s = [...name(sec)];
    append(s, utf8.encode(text));
    append(out, section(0, s));
  }
  return {
    wasm: Uint8Array.from(out),
    capabilities,
    imports: imports.map((im) => `${im.mod}.${im.name}`),
    exports: exportsList,
  };
}
