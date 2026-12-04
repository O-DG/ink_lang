// Ink -> JavaScript code generator (portability back end).
//
// Produces plain ECMAScript 2020 for hosts without WebAssembly GC. The program
// keeps exactly the same semantics as the WebAssembly back end: Int is a checked
// 64-bit integer (BigInt), every index is bounds-checked, traps carry kind and
// line, and all host access still goes through the same WASI-shaped functions,
// so the capability model is unchanged. It favours fidelity over speed.
//
// Value representation:
//   Int -> BigInt      Float -> number     Bool -> boolean    Str -> Uint8Array
//   [T] -> Array       struct -> {f0, f1}  enum -> number tag | {t, p0, p1, ...}
//   T?  -> value | null                    T!   -> {e: Str | null, v}

const RUNTIME = `
const buffer = new ArrayBuffer(65536);
const mem = new Uint8Array(buffer), dv = new DataView(buffer);
const tk = { value: 0 }, tl = { value: 0 };
const MIN = -(2n ** 63n), MAX = 2n ** 63n - 1n;
function trap(kind, line) { tk.value = kind; tl.value = line; const e = new Error('ink trap'); e.inkTrap = true; throw e; }
function ck(v, line) { if (v < MIN || v > MAX) trap(1, line); return v; }
function div(a, b, line) { if (b === 0n) trap(2, line); return ck(a / b, line); }
function rem(a, b, line) { if (b === 0n) trap(2, line); return a % b; }
function shl(a, b, line) { if (b < 0n || b > 63n) trap(7, line); return BigInt.asIntN(64, a << b); }
function shr(a, b, line) { if (b < 0n || b > 63n) trap(7, line); return a >> b; }
function f2i(x, line) { if (!(x >= -9223372036854775808 && x < 9223372036854775808)) trap(9, line); return BigInt(Math.trunc(x)); }
function idx(a, i, line) { if (i < 0n || i >= BigInt(a.length)) trap(3, line); return a[Number(i)]; }
function sidx(s, i, line) { if (i < 0n || i >= BigInt(s.length)) trap(3, line); return BigInt(s[Number(i)]); }
function setIdx(a, i, v, line) { if (i < 0n || i >= BigInt(a.length)) trap(3, line); a[Number(i)] = v; }
function pop(a, line) { if (a.length === 0) trap(4, line); return a.pop(); }
function rep(v, n, line) { if (n < 0n || n > 0x7ffffff0n) trap(8, line); try { return new Array(Number(n)).fill(v); } catch (e) { trap(8, line); } }
function strNew(n, line) { if (n < 0n || n > 0x7ffffff0n) trap(8, line); try { return new Uint8Array(Number(n)); } catch (e) { trap(8, line); } }
function unwrapOpt(x, line) { if (x === null) trap(5, line); return x; }
const fb = new DataView(new ArrayBuffer(8));
function bits(x) { fb.setFloat64(0, x, true); return fb.getBigInt64(0, true); }
class TryErr { constructor(e) { this.e = e; } }
function tryv(r) { if (r.e !== null) throw new TryErr(r.e); return r.v; }
`;

export function generateJs(prog, opts = {}) {
  const { structs, enums, fns } = prog;
  const files = opts.files ?? [];
  const fileIdx = (file) => { const i = files.indexOf(file); return i < 0 ? 0 : i; };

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
  const needs = (...names) => names.some((n) => intr.has(n));
  const imports = [];
  if (needs('__fd_write', '__ffd_write')) imports.push('fd_write');
  if (needs('__fd_read', '__ffd_read')) imports.push('fd_read');
  if (needs('__clock')) imports.push('clock_time_get');
  if (needs('__path_open')) imports.push('path_open');
  if (needs('__fd_close')) imports.push('fd_close');
  if (needs('__args_sizes')) imports.push('args_sizes_get');
  if (needs('__args_get')) imports.push('args_get');
  if (needs('__random')) imports.push('random_get');
  if (needs('__exit')) imports.push('proc_exit');
  const capabilities = [];
  if (needs('__fd_write', '__fd_read')) capabilities.push('io');
  if (needs('__path_open')) capabilities.push('fs');
  if (needs('__clock')) capabilities.push('time');
  if (needs('__args_sizes', '__exit')) capabilities.push('env');
  if (needs('__random')) capabilities.push('rand');

  const strConsts = [], strKeys = new Map();
  function strConst(bytes) {
    const key = Array.from(bytes).join(',');
    if (!strKeys.has(key)) { strKeys.set(key, `S${strConsts.length}`); strConsts.push(`const S${strConsts.length} = new Uint8Array([${key}]);`); }
    return strKeys.get(key);
  }
  // JavaScript identifiers for Ink names (generic instances contain characters like '<').
  const idents = new Map();
  const ident = (n) => {
    if (!idents.has(n)) idents.set(n, /^\w+$/.test(n) ? n : n.replace(/\W/g, '_') + '$' + idents.size);
    return idents.get(n);
  };
  const fname = (n) => 'f_' + ident(n);
  const isPlain = (name) => enums.get(name).plain;

  let lambdaCount = 0;
  // `prefix` keeps the variable names of nested anonymous functions distinct.
  function genFn(f, prefix = '') {
    const nParams = f.params.length;
    let nTmp = 0;
    const tmps = [];
    const tmp = () => { const t = `${prefix}t${nTmp++}`; tmps.push(t); return t; };
    const L = (id) => `${prefix}l${id}`;
    const LN = (pos) => (f.prelude ? 0 : Math.min(pos.line, 0xfffff) + fileIdx(pos.file) * 0x100000);
    let usesTry = false;

    function intOp(o, a, b, line) {
      switch (o) {
        case '+': return `ck(${a} + ${b}, ${line})`;
        case '-': return `ck(${a} - ${b}, ${line})`;
        case '*': return `ck(${a} * ${b}, ${line})`;
        case '/': return `div(${a}, ${b}, ${line})`;
        case '%': return `rem(${a}, ${b}, ${line})`;
        case '+%': return `BigInt.asIntN(64, ${a} + ${b})`;
        case '-%': return `BigInt.asIntN(64, ${a} - ${b})`;
        case '*%': return `BigInt.asIntN(64, ${a} * ${b})`;
        case '&': case '|': case '^': return `(${a} ${o} ${b})`;
        case '<<': return `shl(${a}, ${b}, ${line})`;
        case '>>': return `shr(${a}, ${b}, ${line})`;
        case '==': return `(${a} === ${b})`;
        case '!=': return `(${a} !== ${b})`;
        default: return `(${a} ${o} ${b})`; // < <= > >=
      }
    }
    function compound(o, ty, cur, rhs, line) {
      if (ty === 'int') return intOp(o, cur, rhs, line);
      if (ty === 'float') return `(${cur} ${o} ${rhs})`;
      return `${fname('__str_concat')}(${cur}, ${rhs})`;
    }

    function expr(e) {
      const line = LN(e.pos);
      switch (e.kind) {
        case 'int': return e.value < 0n ? `(${e.value}n)` : `${e.value}n`;
        case 'float': { // the source digits, without leading zeros (strict mode rejects `007.5`)
          const neg = e.text.startsWith('-');
          const body = e.text.slice(neg ? 1 : 0).replace(/^0+(?=\d)/, '');
          return neg ? `(-${body})` : body;
        }
        case 'bool': return String(e.value);
        case 'str': return strConst(e.bytes);
        case 'none': return 'null';
        case 'some': return expr(e.e);
        case 'ident': return e.sym.k === 'local' ? L(e.sym.id) : e.sym.k === 'fn' ? fname(e.sym.name) : expr(e.sym.value);
        case 'lambda': {
          // Captured values are copied when the function value is created (capture by value).
          const lam = e.lam;
          const inner = genFn(lam, `q${lambdaCount++}_`);
          return `(${inner.make})(${lam.captures.map((cap) => L(cap.outer)).join(', ')})`;
        }
        case 'field':
          if (e.fk === 'variant') return isPlain(e.enumName) ? String(e.tag) : `V_${ident(e.enumName)}_${e.tag}`;
          return `${expr(e.e)}.f${e.index}`;
        case 'index':
          return `${e.e.ty.k === 'str' ? 'sidx' : 'idx'}(${expr(e.e)}, ${expr(e.idx)}, ${line})`;
        case 'array': return `[${e.elems.map(expr).join(', ')}]`;
        case 'repeat': return `rep(${expr(e.value)}, ${expr(e.count)}, ${line})`;
        case 'unary':
          if (e.op === '!') return `(!${expr(e.e)})`;
          if (e.ty.k === 'float') return `(-${expr(e.e)})`;
          return `ck(-${expr(e.e)}, ${line})`;
        case 'binary': {
          const o = e.op;
          if (o === '&&' || o === '||') return `(${expr(e.l)} ${o} ${expr(e.r)})`;
          if (o === '??') { const t = tmp(); return `((${t} = ${expr(e.l)}) !== null ? ${t} : ${expr(e.r)})`; }
          const a = expr(e.l), b = expr(e.r);
          switch (e.opty) {
            case 'int': return intOp(o, a, b, line);
            case 'float': case 'bool': case 'enum':
              return `(${a} ${o === '==' ? '===' : o === '!=' ? '!==' : o} ${b})`;
            case 'str':
              if (o === '+') return `${fname('__str_concat')}(${a}, ${b})`;
              return `${o === '!=' ? '!' : ''}${fname('__str_eq')}(${a}, ${b})`;
          }
          throw new Error('js codegen: binary ' + o);
        }
        case 'try': usesTry = true; return `tryv(${expr(e.e)})`;
        case 'call': return call(e, line);
      }
      throw new Error('js codegen: unknown expr ' + e.kind);
    }

    function call(e, line) {
      const a = e.args.map((x) => expr(x.value));
      const num = (i) => `Number(${a[i]})`;
      switch (e.ck) {
        case 'fn': return `${fname(e.fname)}(${a.join(', ')})`;
        case 'closure': return `(${expr(e.callee)})(${a.join(', ')})`;
        case 'struct': return `{ ${a.map((v, i) => `f${i}: ${v}`).join(', ')} }`;
        case 'variant': return `{ t: ${e.tag}${a.map((v, i) => `, p${i}: ${v}`).join('')} }`;
        case 'conv':
          switch (e.conv) {
            case 'i2f': return `Number(${a[0]})`;
            case 'f2i': return `f2i(${a[0]}, ${line})`;
            case 'i2s': return `${fname('__int_to_str')}(${a[0]})`;
            case 'f2s': return `${fname('__float_to_str')}(${a[0]})`;
            case 'b2s': return `${fname('__bool_to_str')}(${a[0]})`;
          }
          break;
        case 'builtin':
          switch (e.bname) {
            case 'len': return `BigInt(${a[0]}.length)`;
            case 'push': return `${a[0]}.push(${a[1]})`;
            case 'pop': return `pop(${a[0]}, ${line})`;
            case 'unwrap': {
              if (e.args[0].value.ty.k !== 'res') return `unwrapOpt(${a[0]}, ${line})`;
              const t = tmp();
              return `((${t} = ${a[0]}).e !== null ? (${fname('__panic_store')}(${t}.e), trap(6, ${line})) : ${t}.v)`;
            }
            case 'panic': return `(${fname('__panic_store')}(${a[0]}), trap(6, ${line}))`;
            case 'exit': return `wasi.proc_exit(Number(BigInt.asIntN(32, ${a[0]})))`;
            case 'assert': return `(${a[0]} || (${fname('__panic_store')}(${a[1]}), trap(6, ${line})))`;
            case 'ok': return `{ e: null, v: ${a[0]} }`;
            case 'err': return `{ e: ${a[0]}, v: undefined }`;
            case 'sqrt': return `Math.sqrt(${a[0]})`;
            case 'floor': return `Math.floor(${a[0]})`;
            case 'ceil': return `Math.ceil(${a[0]})`;
          }
          break;
        case 'intr':
          switch (e.bname) {
            case '__str_new': return `strNew(${a[0]}, ${line})`;
            case '__str_set': return `(${a[0]}[${num(1)}] = ${num(2)})`;
            case '__str_copy': return `${a[0]}.set(${a[2]}.subarray(${num(3)}, ${num(3)} + ${num(4)}), ${num(1)})`;
            case '__mem8': return `(mem[${num(0)}] = ${num(1)})`;
            case '__mem32': return `dv.setUint32(${num(0)}, Number(BigInt.asUintN(32, ${a[1]})), true)`;
            case '__load8': return `BigInt(mem[${num(0)}])`;
            case '__load32': return `BigInt(dv.getUint32(${num(0)}, true))`;
            case '__load64': return `dv.getBigInt64(${num(0)}, true)`;
            case '__f64_bits': return `bits(${a[0]})`;
            case '__fd_write': case '__ffd_write': return `BigInt(wasi.fd_write(${num(0)}, ${num(1)}, ${num(2)}, ${num(3)}))`;
            case '__fd_read': case '__ffd_read': return `BigInt(wasi.fd_read(${num(0)}, ${num(1)}, ${num(2)}, ${num(3)}))`;
            case '__clock': return `BigInt(wasi.clock_time_get(1, 1n, ${num(0)}))`;
            case '__path_open': { const t = tmp(); return `(${t} = ${a[3]}, BigInt(wasi.path_open(3, 0, ${num(0)}, ${num(1)}, ${num(2)}, ${t}, ${t}, 0, 12)))`; }
            case '__fd_close': return `BigInt(wasi.fd_close(${num(0)}))`;
            case '__args_sizes': return `BigInt(wasi.args_sizes_get(${num(0)}, ${num(1)}))`;
            case '__args_get': return `BigInt(wasi.args_get(${num(0)}, ${num(1)}))`;
            case '__random': return `BigInt(wasi.random_get(${num(0)}, ${num(1)}))`;
          }
          break;
      }
      throw new Error('js codegen: unknown call ' + e.ck + ' ' + (e.bname || e.conv || ''));
    }

    const out = [];
    let ind = '    ';
    const emit = (s) => out.push(ind + s);
    function block(stmts) { const saved = ind; ind += '  '; for (const s of stmts) stmt(s); ind = saved; }

    function stmt(s) {
      const line = LN(s.pos);
      switch (s.kind) {
        case 'let':
          emit(s.name === '_' || s.init.ty.k === 'never' ? `${expr(s.init)};` : `${L(s.local)} = ${expr(s.init)};`);
          return;
        case 'assign': {
          const t = s.target, o = s.op[0];
          if (t.kind === 'ident') {
            const v = L(t.sym.id);
            emit(s.op === '=' ? `${v} = ${expr(s.value)};` : `${v} = ${compound(o, s.opty, v, expr(s.value), line)};`);
          } else if (t.kind === 'field') {
            if (s.op === '=') emit(`${expr(t.e)}.f${t.index} = ${expr(s.value)};`);
            else { const ts = tmp(); emit(`${ts} = ${expr(t.e)}; ${ts}.f${t.index} = ${compound(o, s.opty, `${ts}.f${t.index}`, expr(s.value), line)};`); }
          } else if (s.op === '=') {
            emit(`setIdx(${expr(t.e)}, ${expr(t.idx)}, ${expr(s.value)}, ${line});`);
          } else {
            const ta = tmp(), ti = tmp();
            emit(`${ta} = ${expr(t.e)}; ${ti} = ${expr(t.idx)}; setIdx(${ta}, ${ti}, ${compound(o, s.opty, `idx(${ta}, ${ti}, ${line})`, expr(s.value), line)}, ${line});`);
          }
          return;
        }
        case 'if':
          emit(`if (${expr(s.cond)}) {`);
          block(s.then);
          if (s.else) { emit('} else {'); block(s.else); }
          emit('}');
          return;
        case 'while':
          emit(`while (${expr(s.cond)}) {`);
          block(s.body);
          emit('}');
          return;
        case 'for': {
          const i = L(s.local), end = tmp();
          emit(`${i} = ${expr(s.from)}; ${end} = ${expr(s.to)};`);
          emit(`for (; ${i} < ${end}; ${i}++) {`);
          block(s.body);
          emit('}');
          return;
        }
        case 'forin': {
          const ta = tmp(), ti = tmp();
          emit(`${ta} = ${expr(s.iter)};`);
          emit(`for (${ti} = 0; ${ti} < ${ta}.length; ${ti}++) {`);
          ind += '  '; emit(`${L(s.local)} = ${ta}[${ti}];`); ind = ind.slice(2);
          block(s.body);
          emit('}');
          return;
        }
        case 'return': emit(s.value ? `return ${expr(s.value)};` : 'return;'); return;
        case 'break': emit('break;'); return;
        case 'continue': emit('continue;'); return;
        case 'expr': emit(`${expr(s.expr)};`); return;
        case 'match': {
          const m = tmp();
          emit(`${m} = ${expr(s.subject)};`);
          let first = true;
          const en = s.enumName ? enums.get(s.enumName) : null;
          for (const a of s.arms) {
            const k = a.pat.k;
            let cond = null;
            const binds = [];
            if (k === 'none') cond = `${m} === null`;
            else if (k === 'some') { cond = `${m} !== null`; if (a.locals[0] !== null) binds.push(`${L(a.locals[0])} = ${m};`); }
            else if (k === 'ok') { cond = `${m}.e === null`; if (a.locals[0] !== null) binds.push(`${L(a.locals[0])} = ${m}.v;`); }
            else if (k === 'err') { cond = `${m}.e !== null`; if (a.locals[0] !== null) binds.push(`${L(a.locals[0])} = ${m}.e;`); }
            else if (k === 'variant') {
              cond = en.plain ? `${m} === ${a.tag}` : `${m}.t === ${a.tag}`;
              a.locals.forEach((l, i) => { if (l !== null) binds.push(`${L(l)} = ${m}.p${i};`); });
            }
            emit(cond === null ? (first ? '{' : '} else {') : `${first ? '' : '} else '}if (${cond}) {`);
            first = false;
            ind += '  '; for (const b of binds) emit(b); ind = ind.slice(2);
            block(a.body);
          }
          emit('}');
          return;
        }
      }
      throw new Error('js codegen: unknown stmt ' + s.kind);
    }

    block(f.decl.body);
    const decls = [];
    const captured = new Set((f.captures ?? []).map((cap) => cap.inner));
    for (let id = nParams; id < f.locals.length; id++) if (!captured.has(id)) decls.push(L(id));
    decls.push(...tmps);
    const params = f.params.map((_, i) => L(i)).join(', ');
    const head = f.isLambda ? `(${params}) => {` : `  function ${fname(f.name)}(${params}) {`;
    const lines = [head];
    if (decls.length) lines.push(`    let ${decls.join(', ')};`);
    if (usesTry) {
      lines.push('    try {');
      lines.push(...out.map((l) => '  ' + l));
      lines.push('    } catch (e) { if (e instanceof TryErr) return { e: e.e, v: undefined }; throw e; }');
    } else lines.push(...out);
    lines.push('  }');
    if (f.isLambda) return { make: `(${f.captures.map((cap) => L(cap.inner)).join(', ')}) => ${lines.join('\n')}` };
    return lines.join('\n');
  }

  const bodies = live.map((f) => genFn(f));
  const singles = [];
  for (const en of [...enums.values()].sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0))) {
    if (en.plain) continue;
    en.variants.forEach((v, tag) => { if (!v.fields.length) singles.push(`const V_${ident(en.name)}_${tag} = { t: ${tag} };`); });
  }
  const exportsList = [];
  const exp = ['memory: { buffer }', '__trap_kind: tk', '__trap_line: tl'];
  for (const f of live) {
    if (f.prelude) continue;
    if (f.name === 'main') { exp.push(`_start: ${fname('main')}`); exportsList.push('_start'); }
    else if (f.pub) { exp.push(`${JSON.stringify(f.name)}: ${fname(f.name)}`); exportsList.push(f.name); }
  }
  const body = `${RUNTIME}${strConsts.join('\n')}\n${singles.join('\n')}\n${bodies.join('\n')}\n  return { ${exp.join(', ')} };`;
  const meta = `instantiate.imports = ${JSON.stringify(imports)};\ninstantiate.capabilities = ${JSON.stringify(capabilities)};\ninstantiate.files = ${JSON.stringify(files)};\n`;
  const js = `// Generated by the Ink compiler (JavaScript back end). Do not edit.\n// Usage: import program from './this-file.mjs'; import { instantiate } from 'ink/src/host.js'; instantiate(program, {...}).run()\n'use strict';\nexport default function instantiate(wasi) {\n${body}\n}\n${meta}`;
  /** Builds the factory in-process (same object the generated module default-exports). */
  function load() {
    const factory = new Function('wasi', `'use strict';\n${body}`);
    factory.imports = imports; factory.capabilities = capabilities; factory.files = files;
    return factory;
  }
  return { js, load, capabilities, imports: imports.map((n) => `wasi_snapshot_preview1.${n}`), exports: exportsList };
}
