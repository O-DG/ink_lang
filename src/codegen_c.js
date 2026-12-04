// Ink -> C code generator (native back end).
//
// Produces one self-contained C99 file (runtime included) that any C compiler
// turns into a native executable: `cc -O2 out.c -o app`.
//
// Code shape: every Ink expression is flattened into simple C statements whose
// operands are "atoms" (locals, temporaries, literals). This fixes Ink's
// left-to-right evaluation order (C leaves argument order unspecified) and makes
// garbage collection precise: every reference value is stored in a slot of the
// function's root array `r[]` the moment it is produced.
import { RUNTIME_C } from './runtime_c.js';

export function generateC(prog, opts = {}) {
  const { enums, fns } = prog;
  const files = opts.files ?? ['main.ink'];
  const fileIdx = (file) => { const i = files.indexOf(file); return i < 0 ? 0 : i; };

  const reach = new Set();
  const work = [];
  for (const f of fns.values()) if (!f.prelude && f.name === 'main') { reach.add(f.name); work.push(f); }
  while (work.length) {
    const f = work.pop();
    for (const c of f.calls) if (!reach.has(c)) { reach.add(c); work.push(fns.get(c)); }
  }
  const live = [...fns.values()].filter((f) => reach.has(f.name));
  const intr = new Set();
  for (const f of live) for (const i of f.intr) intr.add(i);
  const needs = (...names) => names.some((n) => intr.has(n));
  const capabilities = [];
  if (needs('__fd_write', '__fd_read')) capabilities.push('io');
  if (needs('__path_open')) capabilities.push('fs');
  if (needs('__clock')) capabilities.push('time');
  if (needs('__args_sizes', '__exit')) capabilities.push('env');
  if (needs('__random')) capabilities.push('rand');

  // ---- names, types and static data ----
  const idents = new Map();
  const ident = (n) => {
    if (!idents.has(n)) idents.set(n, `${n.replace(/\W/g, '_')}_${idents.size}`);
    return idents.get(n);
  };
  const fname = (n) => 'f_' + ident(n);
  const isPlain = (t) => t.k === 'enum' && enums.get(t.name).plain;
  const isRef = (t) => !(t.k === 'int' || t.k === 'float' || t.k === 'bool' || isPlain(t));
  const cty = (t) => (t.k === 'int' ? 'int64_t' : t.k === 'float' ? 'double' : isRef(t) ? 'Obj*' : 'int32_t');
  const toVal = (t, a) => (t.k === 'float' ? `VF(${a})` : isRef(t) ? `VP(${a})` : `VI(${a})`);
  const fromSlot = (t, x) => (t.k === 'float' ? `${x}.f` : isRef(t) ? `${x}.p` : t.k === 'int' ? `${x}.i` : `(int32_t)${x}.i`);
  const slotOf = (t) => (t.k === 'float' ? 'f' : isRef(t) ? 'p' : 'i');
  const retTy = (t) => (t.k === 'unit' ? 'void' : cty(t));
  // Array elements: element kind for the runtime, and how to read / write element i of list a.
  const ek = (elem) => (isRef(elem) ? 1 : elem.k === 'bool' ? 2 : 0);
  const elemRead = (elem, a, i) => (elem.k === 'bool' ? `(int32_t)BYTES(${a}->s[0].p)[${i}]` : fromSlot(elem, `${a}->s[0].p->s[${i}]`));
  const elemPlace = (elem, a, i) => (elem.k === 'bool' ? `BYTES(${a}->s[0].p)[${i}]` : `${a}->s[0].p->s[${i}].${slotOf(elem)}`);

  const statics = [];
  const maps = new Map();
  function mapFor(types) { // which slots of an object hold references
    if (!types.some(isRef)) return 'NULL';
    const key = types.map((t) => (isRef(t) ? 1 : 0)).join(',');
    if (!maps.has(key)) { maps.set(key, `M${maps.size}`); statics.push(`static const uint8_t M${maps.size - 1}[] = { ${key} };`); }
    return maps.get(key);
  }
  const strs = new Map();
  function strConst(bytes) {
    const key = Array.from(bytes).join(',');
    if (!strs.has(key)) {
      const name = `S${strs.size}`;
      strs.set(key, name);
      statics.push(`static struct { Obj* next; const uint8_t* map; uint32_t n; uint8_t kind, mark; uint16_t pad; uint8_t b[${Math.max(1, bytes.length)}]; } ${name} = { 0, 0, ${bytes.length}, 2, 0, 0, { ${key || 0} } };`);
    }
    return `((Obj*)&${strs.get(key)})`;
  }
  const singles = new Map();
  function variantConst(ename, tag) { // payload-free variant of an enum that has payloads elsewhere
    const key = `${ename}:${tag}`;
    if (!singles.has(key)) {
      const name = `V${singles.size}`;
      singles.set(key, name);
      statics.push(`static struct { Obj* next; const uint8_t* map; uint32_t n; uint8_t kind, mark; uint16_t pad; Val s[1]; } ${name} = { 0, 0, 1, 0, 0, 0, { { ${tag} } } };`);
    }
    return `((Obj*)&${singles.get(key)})`;
  }
  const protos = [], bodies = [];
  const sigOf = (params, ret, closure) => `${retTy(ret)} (*)(${[...(closure ? ['Obj*'] : []), ...params.map(cty)].join(', ') || 'void'})`;
  const fnRefs = new Map();
  function fnRef(name) { // a named function used as a value: static closure + forwarding wrapper
    if (!fnRefs.has(name)) {
      const f = fns.get(name);
      const w = `w_${ident(name)}`;
      const params = f.params.map((p, i) => `${cty(p.ty)} a${i}`);
      const call = `${fname(name)}(${f.params.map((_, i) => `a${i}`).join(', ')})`;
      bodies.push(`static ${retTy(f.ret)} ${w}(${['Obj* self', ...params].join(', ')}) { (void)self; ${f.ret.k === 'unit' ? '' : 'return '}${call}; }`);
      const name2 = `FR${fnRefs.size}`;
      fnRefs.set(name, name2);
      statics.push(`static struct { Obj* next; const uint8_t* map; uint32_t n; uint8_t kind, mark; uint16_t pad; Val s[1]; } ${name2};`);
      inits.push(`${name2}.n = 1; ${name2}.s[0].i = (int64_t)(intptr_t)&${w};`);
    }
    return `((Obj*)&${fnRefs.get(name)})`;
  }
  const inits = [];
  let lambdaCount = 0;

  // ---- functions ----
  function genFn(f, cname) {
    const nParams = f.params.length;
    const LN = (pos) => (f.prelude ? 0 : Math.min(pos.line, 0xfffff) + fileIdx(pos.file) * 0x100000);
    const decls = [];          // value locals and temporaries
    let nRoots = 0, rootTop = 0, nTmp = 0;
    const newRoot = () => { const k = rootTop++; if (rootTop > nRoots) nRoots = rootTop; return `r[${k}]`; };
    const tmp = (t) => {
      if (isRef(t)) return newRoot();
      const name = `t${nTmp++}`;
      decls.push(`${cty(t)} ${name} = 0;`);
      return name;
    };
    const T_INT = { k: 'int' }, T_BOOL = { k: 'bool' }, T_REF = { k: 'str' };
    // Ink locals: references live in root slots, everything else in C locals.
    const captured = new Set((f.captures ?? []).map((c) => c.inner));
    const lname = [];
    const entry = [];
    f.locals.forEach((ty, id) => {
      const ref = ty.k !== 'err' && ty.k !== 'never' && ty.k !== 'unit' && isRef(ty);
      if (ref) {
        lname[id] = newRoot();
        if (id < nParams) entry.push(`${lname[id]} = p${id};`);
      } else if (id < nParams) lname[id] = `p${id}`;
      else { lname[id] = `l${id}`; decls.push(`${ty.k === 'float' ? 'double' : ty.k === 'int' ? 'int64_t' : 'int32_t'} l${id} = 0;`); }
    });
    const permanentRoots = rootTop;
    (f.captures ?? []).forEach((cap, k) => { entry.push(`${lname[cap.inner]} = ${fromSlot(f.locals[cap.inner], `self->s[${k + 1}]`)};`); });

    const out = [];
    let ind = '  ';
    const emit = (s) => out.push(ind + s);
    const ret = (atom) => emit(`{ INK_LEAVE(); return${atom === undefined ? '' : ' ' + atom}; }`);

    const floatLit = (x) => {
      if (Number.isNaN(x)) return '(0.0/0.0)';
      if (!Number.isFinite(x)) return x > 0 ? 'INFINITY' : '(-INFINITY)';
      if (Object.is(x, -0)) return '(-0.0)';
      const s = String(x);
      return x < 0 ? `(${/[.e]/.test(s) ? s : s + '.0'})` : (/[.e]/.test(s) ? s : s + '.0');
    };
    const intLit = (v) => (v === -(1n << 63n) ? 'INT64_MIN' : v < 0n ? `(-INT64_C(${-v}))` : `INT64_C(${v})`);

    // Int operation on atoms. Trapping operations are stored in a temporary so
    // that traps happen in source order.
    function intOp(o, a, b, line) {
      const trapping = { '+': 'ink_add', '-': 'ink_sub', '*': 'ink_mul', '/': 'ink_div', '%': 'ink_rem', '<<': 'ink_shl', '>>': 'ink_shr' }[o];
      if (trapping) { const t = tmp(T_INT); emit(`${t} = ${trapping}(${a}, ${b}, ${line});`); return t; }
      switch (o) {
        case '+%': return `((int64_t)((uint64_t)${a} + (uint64_t)${b}))`;
        case '-%': return `((int64_t)((uint64_t)${a} - (uint64_t)${b}))`;
        case '*%': return `((int64_t)((uint64_t)${a} * (uint64_t)${b}))`;
        default: return `(${a} ${o} ${b})`; // & | ^ == != < <= > >=
      }
    }
    function compound(o, ty, cur, rhs, line) {
      if (ty === 'int') return intOp(o, cur, rhs, line);
      if (ty === 'float') { const t = tmp({ k: 'float' }); emit(`${t} = ${cur} ${o} ${rhs};`); return t; }
      const t = newRoot();
      emit(`${t} = ${fname('__str_concat')}(${cur}, ${rhs});`);
      return t;
    }
    const panicWith = (msgAtom, line) => { emit(`${fname('__panic_store')}(${msgAtom});`); emit(`ink_trap(6, ${line});`); };

    // Evaluates e, emitting statements; returns an atom, or null if e never returns.
    function expr(e) {
      const line = LN(e.pos);
      switch (e.kind) {
        case 'int': return intLit(e.value);
        case 'float': return floatLit(e.value);
        case 'bool': return e.value ? '1' : '0';
        case 'str': return strConst(e.bytes);
        case 'none': return 'NULL';
        case 'some': {
          const a = expr(e.e);
          if (isRef(e.ty.inner)) return a;
          const t = newRoot();
          emit(`${t} = ink_box(${toVal(e.ty.inner, a)});`);
          return t;
        }
        case 'ident':
          if (e.sym.k === 'local') return lname[e.sym.id];
          if (e.sym.k === 'fn') return fnRef(e.sym.name);
          return expr(e.sym.value);
        case 'field': {
          if (e.fk === 'variant') return enums.get(e.enumName).plain ? String(e.tag) : variantConst(e.enumName, e.tag);
          const o = expr(e.e);
          const t = tmp(e.ty);
          emit(`${t} = ${fromSlot(e.ty, `${o}->s[${e.index}]`)};`);
          return t;
        }
        case 'index': {
          const a = expr(e.e), i = expr(e.idx);
          const t = tmp(e.ty);
          if (e.e.ty.k === 'str') emit(`${t} = ink_sidx(${a}, ${i}, ${line});`);
          else { emit(`INK_BOUNDS(${a}, ${i}, ${line});`); emit(`${t} = ${elemRead(e.ty, a, i)};`); }
          return t;
        }
        case 'array': {
          const elem = e.ty.elem;
          const atoms = e.elems.map(expr);
          const t = newRoot();
          emit(`${t} = ink_list(${atoms.length}, ${ek(elem)});`);
          atoms.forEach((a, i) => emit(`${elemPlace(elem, t, i)} = ${a};`));
          emit(`${t}->s[1].i = ${atoms.length};`);
          return t;
        }
        case 'repeat': {
          const elem = e.ty.elem;
          const v = expr(e.value), n = expr(e.count);
          const t = newRoot();
          emit(`${t} = ink_repeat(${toVal(elem, v)}, ${n}, ${ek(elem)}, ${line});`);
          return t;
        }
        case 'unary': {
          const a = expr(e.e);
          if (e.op === '!') return `(!${a})`;
          if (e.ty.k === 'float') return `(-${a})`;
          const t = tmp(T_INT);
          emit(`${t} = ink_neg(${a}, ${line});`);
          return t;
        }
        case 'binary': return binary(e, line);
        case 'try': {
          const r = expr(e.e);
          const inner = e.e.ty.inner;
          emit(`if (${r}->s[0].p) {`);
          ind += '  ';
          if (JSON.stringify(inner) === JSON.stringify(f.ret.inner) || isRef(inner) === isRef(f.ret.inner)) {
            // same object layout: the error result can be returned as it is
            ret(r);
          } else {
            const nr = newRoot();
            emit(`${nr} = ink_obj(2, ${mapFor([T_REF, f.ret.inner])});`);
            emit(`${nr}->s[0].p = ${r}->s[0].p;`);
            ret(nr);
          }
          ind = ind.slice(2);
          emit('}');
          const t = tmp(inner);
          emit(`${t} = ${fromSlot(inner, `${r}->s[1]`)};`);
          return t;
        }
        case 'lambda': {
          const lam = e.lam;
          const cn = `lam_${lambdaCount++}`;
          genFn(lam, cn);
          const t = newRoot();
          emit(`${t} = ink_obj(${lam.captures.length + 1}, ${mapFor([T_INT, ...lam.captures.map((c) => lam.locals[c.inner])])});`);
          emit(`${t}->s[0].i = (int64_t)(intptr_t)&${cn};`);
          lam.captures.forEach((c, k) => emit(`${t}->s[${k + 1}] = ${toVal(lam.locals[c.inner], lname[c.outer])};`));
          return t;
        }
        case 'call': return call(e, line);
      }
      throw new Error('c codegen: unknown expr ' + e.kind);
    }

    function binary(e, line) {
      const o = e.op;
      if (o === '&&' || o === '||') {
        const t = tmp(T_BOOL);
        emit(`${t} = ${expr(e.l)};`);
        emit(`if (${o === '&&' ? '' : '!'}${t}) {`);
        ind += '  ';
        const r = expr(e.r);
        if (r !== null) emit(`${t} = ${r};`);
        ind = ind.slice(2);
        emit('}');
        return t;
      }
      if (o === '??') {
        const ot = e.l.ty;
        const l = expr(e.l);
        if (l === 'NULL') return expr(e.r); // `none ?? x` is just x
        const t = tmp(e.ty);
        emit(`if (${l} != NULL) {`);
        emit(`  ${t} = ${isRef(ot.inner) ? l : fromSlot(ot.inner, `${l}->s[0]`)};`);
        emit('} else {');
        ind += '  ';
        const r = expr(e.r);
        if (r !== null) emit(`${t} = ${r};`);
        ind = ind.slice(2);
        emit('}');
        return t;
      }
      const a = expr(e.l), b = expr(e.r);
      switch (e.opty) {
        case 'int': return intOp(o, a, b, line);
        case 'float':
          // Arithmetic gets its own statement so that no compiler fuses a*b+c (results must match the other back ends).
          if (o === '+' || o === '-' || o === '*' || o === '/') { const t = tmp(e.ty); emit(`${t} = ${a} ${o} ${b};`); return t; }
          return `(${a} ${o} ${b})`;
        case 'bool': case 'enum': return `(${a} ${o} ${b})`;
        case 'str': {
          if (o === '+') { const t = newRoot(); emit(`${t} = ${fname('__str_concat')}(${a}, ${b});`); return t; }
          const t = tmp(T_BOOL);
          emit(`${t} = ${o === '!=' ? '!' : ''}${fname('__str_eq')}(${a}, ${b});`);
          return t;
        }
      }
      throw new Error('c codegen: binary ' + o);
    }

    // Emits a call; stores a non-unit result in a temporary and returns it.
    function result(ty, callExpr) {
      if (ty.k === 'unit') { emit(`${callExpr};`); return '0'; }
      if (ty.k === 'never') { emit(`${callExpr};`); return null; }
      const t = tmp(ty);
      emit(`${t} = ${callExpr};`);
      return t;
    }

    function call(e, line) {
      const argv = e.args;
      if (e.ck === 'closure') {
        const c = expr(e.callee);
        const a = argv.map((x) => expr(x.value));
        const ft = e.callee.ty;
        return result(e.ty, `((${sigOf(ft.params, ft.ret, true)})(intptr_t)${c}->s[0].i)(${[c, ...a].join(', ')})`);
      }
      const a = argv.map((x) => expr(x.value));
      switch (e.ck) {
        case 'fn': return result(e.ty, `${fname(e.fname)}(${a.join(', ')})`);
        case 'struct': case 'variant': {
          const types = argv.map((x) => x.value.ty);
          const t = newRoot();
          if (e.ck === 'struct') {
            emit(`${t} = ink_obj(${a.length}, ${mapFor(types)});`);
            a.forEach((v, i) => emit(`${t}->s[${i}] = ${toVal(types[i], v)};`));
          } else {
            emit(`${t} = ink_obj(${a.length + 1}, ${mapFor([T_INT, ...types])});`);
            emit(`${t}->s[0].i = ${e.tag};`);
            a.forEach((v, i) => emit(`${t}->s[${i + 1}] = ${toVal(types[i], v)};`));
          }
          return t;
        }
        case 'conv':
          switch (e.conv) {
            case 'i2f': return `((double)${a[0]})`;
            case 'f2i': return result(e.ty, `ink_f2i(${a[0]}, ${line})`);
            case 'i2s': return result(e.ty, `${fname('__int_to_str')}(${a[0]})`);
            case 'f2s': return result(e.ty, `${fname('__float_to_str')}(${a[0]})`);
            case 'b2s': return result(e.ty, `${fname('__bool_to_str')}(${a[0]})`);
          }
          break;
        case 'builtin': {
          const at = argv[0].value.ty;
          switch (e.bname) {
            case 'len':
              if (at.k === 'str') return `((int64_t)${a[0]}->n)`;
              return result(e.ty, `${a[0]}->s[1].i`);
            case 'push': emit(`ink_push(${a[0]}, ${toVal(at.elem, a[1])}, ${ek(at.elem)});`); return '0';
            case 'pop': return result(e.ty, fromSlot(at.elem, `ink_pop(${a[0]}, ${ek(at.elem)}, ${line})`));
            case 'unwrap':
              if (at.k === 'res') {
                emit(`if (${a[0]}->s[0].p) {`);
                ind += '  '; panicWith(`${a[0]}->s[0].p`, line); ind = ind.slice(2);
                emit('}');
                return result(e.ty, fromSlot(at.inner, `${a[0]}->s[1]`));
              }
              emit(`if (${a[0]} == NULL) ink_trap(5, ${line});`);
              return isRef(at.inner) ? a[0] : result(e.ty, fromSlot(at.inner, `${a[0]}->s[0]`));
            case 'panic': panicWith(a[0], line); return null;
            case 'exit': emit(`ink_exit(${a[0]});`); return null;
            case 'assert':
              emit(`if (!${a[0]}) {`);
              ind += '  '; panicWith(a[1], line); ind = ind.slice(2);
              emit('}');
              return '0';
            case 'ok': {
              const t = newRoot();
              emit(`${t} = ink_obj(2, ${mapFor([T_REF, e.ty.inner])});`);
              emit(`${t}->s[1] = ${toVal(e.ty.inner, a[0])};`);
              return t;
            }
            case 'err': {
              const t = newRoot();
              emit(`${t} = ink_obj(2, ${mapFor([T_REF, e.ty.inner])});`);
              emit(`${t}->s[0].p = ${a[0]};`);
              return t;
            }
            case 'sqrt': return `sqrt(${a[0]})`;
            case 'floor': return `floor(${a[0]})`;
            case 'ceil': return `ceil(${a[0]})`;
          }
          break;
        }
        case 'intr':
          switch (e.bname) {
            case '__str_new': return result(e.ty, `ink_str_new(${a[0]}, ${line})`);
            case '__str_set': emit(`BYTES(${a[0]})[${a[1]}] = (uint8_t)${a[2]};`); return '0';
            case '__str_copy': emit(`memmove(BYTES(${a[0]}) + ${a[1]}, BYTES(${a[2]}) + ${a[3]}, (size_t)${a[4]});`); return '0';
            case '__mem8': emit(`ink_st8(${a[0]}, ${a[1]});`); return '0';
            case '__mem32': emit(`ink_st32(${a[0]}, ${a[1]});`); return '0';
            case '__load8': return result(e.ty, `ink_ld8(${a[0]})`);
            case '__load32': return result(e.ty, `(int64_t)ink_ld32(${a[0]})`);
            case '__load64': return result(e.ty, `ink_ld64(${a[0]})`);
            case '__f64_bits': return `ink_bits(${a[0]})`;
            case '__fd_write': case '__ffd_write': return result(e.ty, `ink_fd_write(${a.join(', ')})`);
            case '__fd_read': case '__ffd_read': return result(e.ty, `ink_fd_read(${a.join(', ')})`);
            case '__clock': return result(e.ty, `ink_clock(${a[0]})`);
            case '__path_open': return result(e.ty, `ink_path_open(${a[0]}, ${a[1]}, ${a[2]})`);
            case '__fd_close': return result(e.ty, `ink_fd_close(${a[0]})`);
            case '__args_sizes': return result(e.ty, `ink_args_sizes(${a[0]}, ${a[1]})`);
            case '__args_get': return result(e.ty, `ink_args_get(${a[0]}, ${a[1]})`);
            case '__random': return result(e.ty, `ink_random(${a[0]}, ${a[1]})`);
          }
          break;
      }
      throw new Error('c codegen: unknown call ' + e.ck + ' ' + (e.bname || e.conv || ''));
    }

    function block(stmts) { const saved = ind; ind += '  '; for (const s of stmts) stmt(s); ind = saved; }

    function stmt(s) {
      // Root temporaries are only needed while their statement runs.
      const mark = rootTop;
      stmt1(s);
      rootTop = mark;
    }
    function stmt1(s) {
      const line = LN(s.pos);
      switch (s.kind) {
        case 'let': {
          const a = expr(s.init);
          if (a !== null && s.name !== '_') emit(`${lname[s.local]} = ${a};`);
          return;
        }
        case 'assign': {
          const t = s.target, o = s.op[0];
          if (t.kind === 'ident') {
            const v = lname[t.sym.id];
            const rhs = expr(s.value);
            if (rhs === null) return;
            emit(`${v} = ${s.op === '=' ? rhs : compound(o, s.opty, v, rhs, line)};`);
          } else if (t.kind === 'field') {
            const obj = expr(t.e);
            const place = `${obj}->s[${t.index}].${slotOf(t.ty)}`;
            if (s.op === '=') { const rhs = expr(s.value); if (rhs !== null) emit(`${place} = ${rhs};`); return; }
            const cur = tmp(t.ty);
            emit(`${cur} = ${fromSlot(t.ty, `${obj}->s[${t.index}]`)};`);
            const rhs = expr(s.value);
            if (rhs === null) return;
            emit(`${place} = ${compound(o, s.opty, cur, rhs, line)};`);
          } else {
            const elem = t.ty;
            const a = expr(t.e), i = expr(t.idx);
            const place = elemPlace(elem, a, i);
            if (s.op === '=') {
              const rhs = expr(s.value);
              if (rhs === null) return;
              emit(`INK_BOUNDS(${a}, ${i}, ${line});`);
              emit(`${place} = ${rhs};`);
              return;
            }
            emit(`INK_BOUNDS(${a}, ${i}, ${line});`);
            const cur = tmp(elem);
            emit(`${cur} = ${elemRead(elem, a, i)};`);
            const rhs = expr(s.value);
            if (rhs === null) return;
            const v = compound(o, s.opty, cur, rhs, line);
            emit(`INK_BOUNDS(${a}, ${i}, ${line});`); // the right-hand side may have changed the length
            emit(`${place} = ${v};`);
          }
          return;
        }
        case 'if': {
          const c = expr(s.cond);
          emit(`if (${c}) {`);
          block(s.then);
          if (s.else) { emit('} else {'); block(s.else); }
          emit('}');
          return;
        }
        case 'while': {
          emit('for (;;) {');
          ind += '  ';
          const c = expr(s.cond);
          emit(`if (!${c}) break;`);
          ind = ind.slice(2);
          block(s.body);
          emit('}');
          return;
        }
        case 'for': {
          const i = lname[s.local], end = tmp(T_INT);
          emit(`${i} = ${expr(s.from)};`);
          emit(`${end} = ${expr(s.to)};`);
          emit(`for (; ${i} < ${end}; ${i}++) {`);
          block(s.body);
          emit('}');
          return;
        }
        case 'forin': {
          const elem = s.iter.ty.elem;
          const a = newRoot(), i = tmp(T_INT);
          emit(`${a} = ${expr(s.iter)};`);
          emit(`for (${i} = 0; ${i} < ${a}->s[1].i; ${i}++) {`);
          emit(`  ${lname[s.local]} = ${elemRead(elem, a, i)};`);
          block(s.body);
          emit('}');
          return;
        }
        case 'return': {
          if (!s.value) { ret(); return; }
          const a = expr(s.value);
          if (a !== null) ret(a);
          return;
        }
        case 'break': emit('break;'); return;
        case 'continue': emit('continue;'); return;
        case 'expr': expr(s.expr); return;
        case 'match': {
          const st = s.subject.ty;
          const m = expr(s.subject);
          const en = s.enumName ? enums.get(s.enumName) : null;
          let first = true;
          for (const arm of s.arms) {
            const k = arm.pat.k;
            let cond = null;
            const binds = [];
            const bind = (id, ty, src) => { if (id !== null && id !== undefined) binds.push(`${lname[id]} = ${fromSlot(ty, src)};`); };
            if (k === 'none') cond = `${m} == NULL`;
            else if (k === 'some') {
              cond = `${m} != NULL`;
              if (arm.locals[0] !== null) binds.push(isRef(st.inner) ? `${lname[arm.locals[0]]} = ${m};` : `${lname[arm.locals[0]]} = ${fromSlot(st.inner, `${m}->s[0]`)};`);
            } else if (k === 'ok') { cond = `${m}->s[0].p == NULL`; bind(arm.locals[0], st.inner, `${m}->s[1]`); }
            else if (k === 'err') { cond = `${m}->s[0].p != NULL`; bind(arm.locals[0], T_REF, `${m}->s[0]`); }
            else if (k === 'variant') {
              cond = en.plain ? `${m} == ${arm.tag}` : `${m}->s[0].i == ${arm.tag}`;
              arm.locals.forEach((l, i) => bind(l, en.variants[arm.tag].fields[i], `${m}->s[${i + 1}]`));
            }
            emit(cond === null ? (first ? '{' : '} else {') : `${first ? '' : '} else '}if (${cond}) {`);
            first = false;
            for (const b of binds) emit('  ' + b);
            block(arm.body);
          }
          emit('}');
          return;
        }
      }
      throw new Error('c codegen: unknown stmt ' + s.kind);
    }

    block(f.decl.body);
    const params = [...(f.isLambda ? ['Obj* self'] : []), ...f.params.map((p, i) => `${cty(p.ty)} p${i}`)].join(', ') || 'void';
    const proto = `static ${retTy(f.ret)} ${cname}(${params})`;
    protos.push(proto + ';');
    const lines = [proto + ' {'];
    const frame = (nRoots + decls.length) * 8 + 1024; // every local and temporary is at most 8 bytes
    if (frame > 65536) lines.push(`  INK_ENTER_BIG(${frame});`);
    if (nRoots) lines.push(`  Obj* r[${nRoots}] = { 0 }; Frame fr = { ink_top, r, ${nRoots} }; ink_top = &fr;`, '#define INK_LEAVE() (ink_top = fr.prev)');
    else lines.push('#define INK_LEAVE() ((void)0)');
    if (f.isLambda) lines.push('  (void)self;');
    lines.push('  INK_ENTER();');
    for (const d of decls) lines.push('  ' + d);
    for (const en of entry) lines.push('  ' + en);
    lines.push(...out);
    if (f.ret.k === 'unit') lines.push('  INK_LEAVE();');
    else lines.push('  ink_trap(0, 0);'); // unreachable: every path returns (checked by the compiler)
    lines.push('#undef INK_LEAVE', '}');
    bodies.push(lines.join('\n'));
    void permanentRoots; void captured;
  }

  for (const f of live) genFn(f, fname(f.name));

  const hasMain = reach.has('main');
  const c = [
    '/* Generated by the Ink compiler (C back end). Do not edit. */',
    '/* Build: cc -O2 -ffp-contract=off this-file.c -o program   (add -lm on Unix) */',
    `static const char* const ink_files[] = { ${files.map((x) => JSON.stringify(x)).join(', ')} };`,
    `enum { INK_NFILES = ${files.length} };`,
    RUNTIME_C,
    statics.join('\n'),
    protos.join('\n'),
    bodies.join('\n\n'),
    'int main(int argc, char** argv) {',
    '  char base;',
    '  ink_stack_base = &base; ink_init(argc, argv);',
    ...inits.map((x) => '  ' + x),
    hasMain ? `  ${fname('main')}();` : '',
    '  fflush(stdout);',
    '  return 0;',
    '}',
    '',
  ].join('\n');
  return { c, capabilities, imports: [], exports: hasMain ? ['main'] : [] };
}
