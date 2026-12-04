import { InkError } from './diag.js';

// ---- Types -----------------------------------------------------------------
export const T = {
  Int: { k: 'int' }, Float: { k: 'float' }, Bool: { k: 'bool' }, Str: { k: 'str' },
  Unit: { k: 'unit' }, Never: { k: 'never' }, Err: { k: 'err' },
};
export const tArr = (elem) => ({ k: 'array', elem });
export const tOpt = (inner) => ({ k: 'opt', inner });
export const tRes = (inner) => ({ k: 'res', inner });

export function tstr(t) {
  switch (t.k) {
    case 'int': return 'Int';
    case 'float': return 'Float';
    case 'bool': return 'Bool';
    case 'str': return 'Str';
    case 'unit': return 'Unit';
    case 'never': return 'Never';
    case 'err': return '<error>';
    case 'array': return `[${tstr(t.elem)}]`;
    // Function types are parenthesized wherever a following `?`, `!`, `uses` or
    // `,` could otherwise be read as belonging to them, so the text reads back
    // as the same type. (Type *identity* does not depend on this text: see tkey.)
    case 'opt': return `${paren(t.inner)}?`;
    case 'res': return `${paren(t.inner)}!`;
    case 'fn': return `fn(${tlist(t.params)})${t.ret.k === 'unit' ? '' : ' -> ' + paren(t.ret)}${t.effects.length ? ' uses ' + t.effects.join(', ') : ''}`;
    default: return t.name;
  }
}
const paren = (t) => (t.k === 'fn' ? `(${tstr(t)})` : tstr(t));
// Types in a comma-separated list: a function type ending in `uses a, b` needs parentheses.
const tlist = (ts) => ts.map((t) => (t.k === 'fn' && t.effects.length ? paren(t) : tstr(t))).join(', ');

// Canonical structural key of a type. Two types are the same type exactly when
// their keys are equal. Every component is explicitly delimited, and struct and
// enum names are unique (generic instances get unique names when created), so
// distinct types can never share a key.
export function tkey(t) {
  switch (t.k) {
    case 'array': return `[${tkey(t.elem)}]`;
    case 'opt': return `?(${tkey(t.inner)})`;
    case 'res': return `!(${tkey(t.inner)})`;
    case 'fn': return `fn(${t.params.map(tkey).join(';')})->(${tkey(t.ret)})uses{${t.effects.join(';')}}`;
    case 'struct': case 'enum': return `${t.k}@${t.name}`;
    default: return `#${t.k}`;
  }
}
const same = (a, b) => tkey(a) === tkey(b);
// A function value may be used where a function type with *more* effects is expected.
const fnCompatible = (from, to) => from.k === 'fn' && to.k === 'fn' && from.params.length === to.params.length
  && from.params.every((p, i) => same(p, to.params[i])) && same(from.ret, to.ret) && from.effects.every((e) => to.effects.includes(e));
const ok = (from, to) => from.k === 'err' || to.k === 'err' || from.k === 'never' || same(from, to) || fnCompatible(from, to);

// Effects (capabilities). A function may only perform an effect it declares.
export const EFFECTS = new Set(['io', 'fs', 'time', 'env', 'rand', 'net']);

// Low-level intrinsics, usable only inside the built-in prelude.
const INTR = {
  __str_new: { params: [T.Int], ret: T.Str },
  __str_set: { params: [T.Str, T.Int, T.Int], ret: T.Unit },
  __str_copy: { params: [T.Str, T.Int, T.Str, T.Int, T.Int], ret: T.Unit },
  __mem8: { params: [T.Int, T.Int], ret: T.Unit },
  __mem32: { params: [T.Int, T.Int], ret: T.Unit },
  __load8: { params: [T.Int], ret: T.Int },
  __load32: { params: [T.Int], ret: T.Int },
  __load64: { params: [T.Int], ret: T.Int },
  __f64_bits: { params: [T.Float], ret: T.Int },
  __fd_write: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'io' },
  __fd_read: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'io' },
  __clock: { params: [T.Int], ret: T.Int, effect: 'time' },
  __ffd_write: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'fs' },
  __ffd_read: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'fs' },
  __path_open: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'fs' },
  __fd_close: { params: [T.Int], ret: T.Int, effect: 'fs' },
  __args_sizes: { params: [T.Int, T.Int], ret: T.Int, effect: 'env' },
  __args_get: { params: [T.Int, T.Int], ret: T.Int, effect: 'env' },
  __random: { params: [T.Int, T.Int], ret: T.Int, effect: 'rand' },
  __net_connect: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'net' },
  __net_recv: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'net' },
  __net_send: { params: [T.Int, T.Int, T.Int, T.Int], ret: T.Int, effect: 'net' },
  __net_close: { params: [T.Int], ret: T.Int, effect: 'net' },
  __net_port: { params: [T.Int], ret: T.Int, effect: 'net' },
  __net_unlisten: { params: [T.Int], ret: T.Int, effect: 'net' },
  __net_listen: { params: [T.Int, T.Int, T.Int], ret: T.Int, effect: 'net' },
  __net_poll: { params: [T.Int, T.Int, T.Int], ret: T.Int, effect: 'net' },
  __net_accept: { params: [T.Int, T.Int], ret: T.Int, effect: 'net' },
};
const FLOAT_FNS = new Set(['sqrt', 'floor', 'ceil']);
const POLY = new Set(['len', 'push', 'pop', 'unwrap', 'panic', 'assert', 'ok', 'err', 'exit']);
const TYPE_NAMES = new Set(['Int', 'Float', 'Bool', 'Str']);
const TYPE_HINTS = {
  int: 'Int', i32: 'Int', i64: 'Int', u32: 'Int', u64: 'Int', long: 'Int', number: 'Int', integer: 'Int', usize: 'Int',
  float: 'Float', f32: 'Float', f64: 'Float', double: 'Float',
  bool: 'Bool', boolean: 'Bool',
  string: 'Str', String: 'Str', str: 'Str', char: 'Str',
};

function editDistance(a, b) {
  const m = a.length, n = b.length;
  let prev = Array.from({ length: n + 1 }, (_, j) => j);
  for (let i = 1; i <= m; i++) {
    const cur = [i];
    for (let j = 1; j <= n; j++) {
      cur[j] = Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    }
    prev = cur;
  }
  return prev[n];
}
function closest(name, candidates) {
  let best = null, bd = Infinity;
  for (const c of candidates) {
    if (c.startsWith('__')) continue;
    const d = editDistance(name.toLowerCase(), c.toLowerCase());
    if (d < bd) { bd = d; best = c; }
  }
  return best !== null && bd <= Math.max(1, Math.floor(name.length / 3)) ? best : null;
}

// ---- Checker ---------------------------------------------------------------
export function check(items, mods = new Map()) {
  const errors = [];
  const structs = new Map(), enums = new Map(), fns = new Map(), consts = new Map();
  // Generic declarations are templates; concrete instances such as `Pair<Int, Str>`
  // are created on demand and stored in structs/enums/fns under that name.
  const generics = new Map(); // name -> declaration with type parameters
  let tenv = null;            // type parameter -> type, while resolving inside an instance
  let instances = 0;
  let lenient = false;              // checking a generic body with unknown type arguments
  const calledGenerics = new Set(); // generic functions instantiated with concrete types, and generic types instantiated at all
  const withEnv = (env, fn) => { const saved = tenv; tenv = env; try { return fn(); } finally { tenv = saved; } };
  const report = (e) => { if (e instanceof InkError) errors.push(e); else throw e; };
  const fail = (code, msg, pos, hint) => { throw new InkError(code, msg, pos, hint); };

  const globalKind = (name) => {
    if (TYPE_NAMES.has(name)) return 'built-in type';
    if (POLY.has(name) || FLOAT_FNS.has(name)) return 'built-in function';
    if (generics.has(name)) return `generic ${generics.get(name).kind === 'fn' ? 'function' : generics.get(name).kind}`;
    if (structs.has(name)) return 'struct';
    if (enums.has(name)) return 'enum';
    if (consts.has(name)) return 'constant';
    if (fns.has(name)) return fns.get(name).prelude ? 'built-in function' : 'function';
    return null;
  };

  // Pass 1: collect names.
  for (const it of items) {
    try {
      const dot = it.name.indexOf('.');
      const plain = dot >= 0 ? it.name.slice(dot + 1) : it.name; // without the module name
      if (!it.prelude && plain.startsWith('__')) fail('E0206', `names starting with '__' are reserved for the compiler`, it.pos);
      if (plain === '_') fail('E0206', `'_' cannot be used as a declaration name`, it.pos);
      // a module may not redeclare a built-in either (print, Map, NetConn, ...)
      const preludeDecl = (n) => { const x = fns.get(n) ?? structs.get(n) ?? enums.get(n) ?? consts.get(n) ?? generics.get(n); return !!x && !!(x.prelude || x.decl?.prelude); };
      const prev = dot >= 0 && (TYPE_NAMES.has(plain) || POLY.has(plain) || FLOAT_FNS.has(plain) || preludeDecl(plain)) ? globalKind(plain) : globalKind(it.name);
      if (prev) fail('E0201', `'${it.name}' is already defined as a ${prev}`, it.pos, 'choose a different name');
      if (it.tparams && it.tparams.length) {
        const seen = new Set();
        for (const tp of it.tparams) {
          if (seen.has(tp) || TYPE_NAMES.has(tp)) fail('E0201', `invalid type parameter name '${tp}'`, it.pos, 'type parameters need unique names that are not built-in types, e.g. <T, U>');
          seen.add(tp);
        }
        if (it.kind === 'fn' && it.pub) fail('E0311', `generic function '${it.name}' cannot be 'pub'`, it.pos, 'export a non-generic wrapper function instead');
        if (it.kind === 'fn' && it.name === 'main') fail('E0311', `'main' cannot be generic`, it.pos);
        generics.set(it.name, it);
      } else if (it.kind === 'struct') structs.set(it.name, { name: it.name, decl: it, fields: [] });
      else if (it.kind === 'enum') enums.set(it.name, { name: it.name, decl: it, variants: [], plain: true });
      else if (it.kind === 'const') consts.set(it.name, { name: it.name, decl: it, ty: T.Err, value: null });
      else fns.set(it.name, { name: it.name, decl: it, prelude: !!it.prelude, pub: it.pub, params: [], ret: T.Unit, effects: new Set(), calls: new Set(), intr: new Set(), locals: [], captures: [] });
    } catch (e) { report(e); }
  }

  function resolveType(node) {
    if (node.k === 'array') {
      const elem = resolveType(node.elem);
      return tArr(elem);
    }
    if (node.k === 'opt') {
      const inner = resolveType(node.inner);
      if (inner.k === 'opt') fail('E0312', 'nested optional types (T??) are not supported', node.pos, 'wrap the inner optional in a struct or enum');
      return tOpt(inner);
    }
    if (node.k === 'res') return tRes(resolveType(node.inner));
    if (node.k === 'name' && node.name.startsWith('__') && node.pos.file !== '<prelude>') {
      fail('E0206', `type '${node.name}' is internal to the compiler and cannot be used in user code`, node.pos);
    }
    if (node.k === 'name' && tenv && tenv.has(node.name)) {
      if (node.args && node.args.length) fail('E0301', `type parameter '${node.name}' does not take type arguments`, node.pos);
      return tenv.get(node.name);
    }
    if (node.k === 'name' && generics.has(node.name) && generics.get(node.name).kind !== 'fn') {
      const g = generics.get(node.name);
      const args = (node.args ?? []).map(resolveType);
      if (args.length !== g.tparams.length) {
        fail('E0301', `type '${g.name}' takes ${g.tparams.length} type argument(s), found ${args.length}`, node.pos, `write ${g.name}<${g.tparams.join(', ')}> with concrete types`);
      }
      // map_get returns V?, so a Map of optionals would need V?? (reported here, not inside the prelude)
      if (g.name === 'Map' && g.prelude && args[0].k === 'opt') {
        fail('E0312', `the values of a Map cannot be optional (map_get would have to return ${tstr(args[0])}?)`, node.pos, 'store the inner type and use map_has / map_remove for absent values, or wrap the optional in a struct');
      }
      return instType(g, args);
    }
    if (node.k === 'name' && node.args && node.args.length) fail('E0301', `type '${node.name}' does not take type arguments`, node.pos);
    if (node.k === 'fn') {
      for (const e of node.effects) if (!EFFECTS.has(e.name)) fail('E0401', `unknown effect '${e.name}'`, e.pos, `known effects: ${[...EFFECTS].join(', ')}`);
      return { k: 'fn', params: node.params.map(resolveType), ret: node.ret ? resolveType(node.ret) : T.Unit, effects: [...new Set(node.effects.map((e) => e.name))].sort() };
    }
    switch (node.name) {
      case 'Int': return T.Int;
      case 'Float': return T.Float;
      case 'Bool': return T.Bool;
      case 'Str': return T.Str;
    }
    if (structs.has(node.name)) return { k: 'struct', name: node.name };
    if (enums.has(node.name)) return { k: 'enum', name: node.name };
    let hint = null;
    if (TYPE_HINTS[node.name]) hint = `did you mean '${TYPE_HINTS[node.name]}'?`;
    else if (node.name === 'void' || node.name === 'Unit') hint = 'functions that return nothing simply omit the `-> Type` part';
    else {
      const c = closest(node.name, [...TYPE_NAMES, ...structs.keys(), ...enums.keys()]);
      if (c) hint = `did you mean '${c}'?`;
    }
    fail('E0203', `unknown type '${node.name}'`, node.pos, hint || 'built-in types are Int, Float, Bool, Str, [T] and T?');
  }

  // ---- generics -----------------------------------------------------------
  // Instances are identified by the structural keys of their type arguments and
  // given a unique readable name such as `Pair<Int, Str>`.
  const instKeys = new Map(), instNames = new Set(), instDepth = new Map();
  const tdepth = (t) => {
    switch (t.k) {
      case 'array': return 1 + tdepth(t.elem);
      case 'opt': case 'res': return 1 + tdepth(t.inner);
      case 'fn': return 1 + Math.max(tdepth(t.ret), ...t.params.map(tdepth));
      case 'struct': case 'enum': return instDepth.get(t.name) ?? 0;
      default: return 0;
    }
  };
  // Number of nodes in a type (generic instances count their arguments).
  const instSize = new Map();
  const tsize = (t) => {
    switch (t.k) {
      case 'array': return 1 + tsize(t.elem);
      case 'opt': case 'res': return 1 + tsize(t.inner);
      case 'fn': return 1 + tsize(t.ret) + t.params.reduce((n, p) => n + tsize(p), 0);
      case 'struct': case 'enum': return instSize.get(t.name) ?? 1;
      default: return 1;
    }
  };
  const hasNestedOpt = (t) => {
    switch (t.k) {
      case 'opt': return t.inner.k === 'opt' || hasNestedOpt(t.inner);
      case 'array': return hasNestedOpt(t.elem);
      case 'res': return hasNestedOpt(t.inner);
      case 'fn': return t.params.some(hasNestedOpt) || hasNestedOpt(t.ret);
      default: return false;
    }
  };
  const instName = (g, targs) => {
    // Bound depth and total size before any text is built: both grow without
    // limit (size even exponentially) under unbounded generic recursion.
    const depth = 1 + Math.max(0, ...targs.map(tdepth));
    const size = 1 + targs.reduce((n, t) => n + tsize(t), 0);
    if (targs.some(hasNestedOpt)) fail('E0312', `nested optional types (T??) are not supported (in an instance of '${g.name}')`, g.pos, 'wrap the inner optional in a struct or enum');
    if (size > 4000) fail('E0101', `generic instantiation of '${g.name}' is too large: its type arguments have more than 4000 parts (unbounded generic recursion?)`, g.pos, 'a generic function or type must not instantiate itself with an ever-growing type');
    const key = `${g.name}<${targs.map(tkey).join(',')}>`;
    let name = instKeys.get(key);
    if (name === undefined) {
      if (depth > 48) fail('E0101', `generic instantiation of '${g.name}' is nested too deeply (unbounded generic recursion?)`, g.pos, 'a generic function or type must not instantiate itself with an ever-growing type');
      const base = `${g.name}<${tlist(targs)}>`;
      name = base;
      for (let n = 2; instNames.has(name); n++) name = `${base}#${n}`;
      instNames.add(name);
      instKeys.set(key, name);
      instDepth.set(name, depth);
      instSize.set(name, size);
    }
    return name;
  };
  const envOf = (g, targs) => new Map(g.tparams.map((tp, i) => [tp, targs[i]]));
  function countInstance(pos) {
    if (++instances > 20000) fail('E0101', 'too many generic instantiations (unbounded generic recursion?)', pos);
  }
  // Concrete struct/enum type for a generic declaration applied to type arguments.
  function instType(g, targs) {
    calledGenerics.add(g.name);
    const name = instName(g, targs);
    const table = g.kind === 'struct' ? structs : enums;
    if (!table.has(name)) {
      countInstance(g.pos);
      const info = g.kind === 'struct' ? { name, decl: g, fields: [], tmpl: g.name, targs } : { name, decl: g, variants: [], plain: true, tmpl: g.name, targs };
      table.set(name, info);
      try {
        withEnv(envOf(g, targs), () => {
          const seen = new Set();
          if (g.kind === 'struct') {
            for (const f of g.fields) {
              if (seen.has(f.name)) fail('E0201', `duplicate field '${f.name}' in struct '${g.name}'`, f.pos);
              seen.add(f.name);
              info.fields.push({ name: f.name, ty: resolveType(f.type), mut: f.mut });
            }
          } else {
            if (g.variants.length === 0) fail('E0100', `enum '${g.name}' must have at least one variant`, g.pos);
            for (const v of g.variants) {
              if (seen.has(v.name)) fail('E0201', `duplicate variant '${v.name}' in enum '${g.name}'`, v.pos);
              seen.add(v.name);
              const fields = v.fields.map(resolveType);
              if (fields.length) info.plain = false;
              info.variants.push({ name: v.name, fields });
            }
          }
        });
      } catch (e) { table.delete(name); throw e; }
    }
    return { k: g.kind, name };
  }
  // Concrete function for a generic function applied to type arguments. Its body
  // is a fresh copy of the template and is checked later like any other function.
  function instFn(g, targs, pos) {
    const name = instName(g, targs);
    if (!fns.has(name)) {
      countInstance(pos);
      const decl = structuredClone(g);
      const f = { name, decl, prelude: !!g.prelude, pub: false, params: [], ret: T.Unit, effects: new Set(), calls: new Set(), intr: new Set(), locals: [], captures: [], tenv: envOf(g, targs), tmpl: g.name };
      f.unknownArgs = targs.some((t) => tkey(t).includes('#err'));
      if (!f.unknownArgs) calledGenerics.add(g.name);
      withEnv(f.tenv, () => {
        for (const p of decl.params) f.params.push({ name: p.name, ty: resolveType(p.type), pos: p.pos });
        if (decl.ret) f.ret = resolveType(decl.ret);
        for (const e of decl.effects) {
          if (!EFFECTS.has(e.name)) fail('E0401', `unknown effect '${e.name}'`, e.pos, `known effects: ${[...EFFECTS].join(', ')}`);
          f.effects.add(e.name);
        }
      });
      fns.set(name, f);
    }
    return fns.get(name);
  }
  // Does the type syntax `node` mention a type parameter of `tps` that is not bound in env?
  function unbound(node, env, tps) {
    if (!node) return false;
    if (node.k === 'name') return (tps.includes(node.name) && !env.has(node.name)) || (node.args ?? []).some((a) => unbound(a, env, tps));
    if (node.k === 'array') return unbound(node.elem, env, tps);
    if (node.k === 'opt' || node.k === 'res') return unbound(node.inner, env, tps);
    if (node.k === 'fn') return node.params.some((x) => unbound(x, env, tps)) || unbound(node.ret, env, tps);
    return false;
  }
  // Binds type parameters by matching type syntax against an actual type.
  function unify(node, ty, env, tps) {
    if (!node || !ty || ty.k === 'err' || ty.k === 'never') return;
    if (node.k === 'name') {
      if (tps.includes(node.name)) { if (!env.has(node.name) && ty.k !== 'unit') env.set(node.name, ty); return; }
      if (node.args && node.args.length && (ty.k === 'struct' || ty.k === 'enum')) {
        const info = (ty.k === 'struct' ? structs : enums).get(ty.name);
        if (info && info.tmpl === node.name) node.args.forEach((a, i) => unify(a, info.targs[i], env, tps));
      }
    } else if (node.k === 'array') { if (ty.k === 'array') unify(node.elem, ty.elem, env, tps); }
    else if (node.k === 'opt') { if (ty.k === 'opt') unify(node.inner, ty.inner, env, tps); }
    else if (node.k === 'res') { if (ty.k === 'res') unify(node.inner, ty.inner, env, tps); }
    else if (node.k === 'fn' && ty.k === 'fn') {
      node.params.forEach((x, i) => unify(x, ty.params[i], env, tps));
      unify(node.ret, ty.ret, env, tps);
    }
  }
  // Checks arguments against generic parameter type syntax, inferring type
  // parameters from the arguments (and from the expected type, bound beforehand).
  function inferArgs(e, g, nodes, env) {
    const tps = g.tparams;
    const later = [];
    e.args.forEach((a, i) => {
      if (!unbound(nodes[i], env, tps)) { val(a.value, withEnv(env, () => resolveType(nodes[i]))); return; }
      const v = a.value;
      const needsContext = v.kind === 'none' || (v.kind === 'array' && v.elems.length === 0)
        || (v.kind === 'call' && v.callee.kind === 'ident' && v.callee.name === 'err');
      if (needsContext) { later.push(i); return; }
      unify(nodes[i], val(v), env, tps);
    });
    for (const tp of tps) {
      // With unknown types around (an earlier error, or an uncalled generic body) stay quiet.
      if (!env.has(tp) && (lenient || e.args.some((a) => a.value.ty && tkey(a.value.ty).includes('#err')))) env.set(tp, T.Err);
      if (!env.has(tp)) {
        fail('E0318', `cannot infer type parameter '${tp}' of '${g.name}'`, e.pos,
          'the argument types (or the expected result type) must determine every type parameter; add a type annotation such as `let x: Type = ...`');
      }
    }
    for (const i of later) val(e.args[i].value, withEnv(env, () => resolveType(nodes[i])));
    const targs = tps.map((tp) => env.get(tp));
    // arguments checked before their parameter type was known must still match
    withEnv(env, () => e.args.forEach((a, i) => {
      const pt = resolveType(nodes[i]);
      if (!ok(a.value.ty, pt)) mismatch(pt, a.value.ty, a.value.pos);
    }));
    return targs;
  }
  // Type arguments implied by an expected type that is an instance of generic g.
  function bindFromWant(g, want, env) {
    if (!want || (want.k !== 'struct' && want.k !== 'enum')) return;
    const info = (want.k === 'struct' ? structs : enums).get(want.name);
    if (info && info.tmpl === g.name) g.tparams.forEach((tp, i) => env.set(tp, info.targs[i]));
  }
  function genericVariant(e, g, variantName, args, want, pos) {
    const tag = g.variants.findIndex((v) => v.name === variantName);
    if (tag < 0) {
      const sug = closest(variantName, g.variants.map((v) => v.name));
      fail('E0205', `enum '${g.name}' has no variant '${variantName}'`, pos, sug ? `did you mean '${g.name}.${sug}'?` : `variants: ${g.variants.map((v) => v.name).join(', ')}`);
    }
    const v = g.variants[tag];
    const env = new Map();
    bindFromWant(g, want, env);
    if (args === null) {
      if (v.fields.length) fail('E0301', `variant '${g.name}.${v.name}' has a payload and must be constructed with arguments`, pos);
      for (const tp of g.tparams) {
        if (!env.has(tp)) fail('E0318', `cannot infer type parameter '${tp}' of '${g.name}' for '${g.name}.${v.name}'`, pos, `add a type annotation, e.g. \`let x: ${g.name}<...> = ${g.name}.${v.name}\``);
      }
      return { ty: instType(g, g.tparams.map((tp) => env.get(tp))), tag };
    }
    positional(e, 'an enum variant');
    if (v.fields.length === 0) fail('E0301', `variant '${g.name}.${v.name}' has no payload`, pos, `write ${g.name}.${v.name} without parentheses`);
    argCount(e, v.fields.length);
    return { ty: instType(g, inferArgs(e, g, v.fields, env)), tag };
  }

  // Pass 2: resolve signatures.
  for (const s of structs.values()) {
    if (s.tmpl) continue; // generic instances are completed when they are created
    try {
      const seen = new Set();
      for (const f of s.decl.fields) {
        if (seen.has(f.name)) fail('E0201', `duplicate field '${f.name}' in struct '${s.name}'`, f.pos);
        seen.add(f.name);
        s.fields.push({ name: f.name, ty: resolveType(f.type), mut: f.mut });
      }
    } catch (e) { report(e); }
  }
  for (const en of enums.values()) {
    if (en.tmpl) continue;
    try {
      const seen = new Set();
      if (en.decl.variants.length === 0) fail('E0100', `enum '${en.name}' must have at least one variant`, en.decl.pos);
      for (const v of en.decl.variants) {
        if (seen.has(v.name)) fail('E0201', `duplicate variant '${v.name}' in enum '${en.name}'`, v.pos);
        seen.add(v.name);
        const fields = v.fields.map(resolveType);
        if (fields.length) en.plain = false;
        en.variants.push({ name: v.name, fields });
      }
    } catch (e) { report(e); }
  }
  for (const c of consts.values()) {
    try {
      c.ty = resolveType(c.decl.type);
      const v = c.decl.value;
      const lt = v.kind === 'int' ? T.Int : v.kind === 'float' ? T.Float : v.kind === 'str' ? T.Str : v.kind === 'bool' ? T.Bool
        : (v.kind === 'unary' && v.op === '-' && v.e.kind === 'float') ? T.Float : null;
      if (!lt) fail('E0313', `constant '${c.name}' must be initialized with a literal`, v.pos, 'constants accept Int, Float, Bool and Str literals; compute other values in a function');
      if (!same(lt, c.ty)) fail('E0300', `constant '${c.name}' is declared as ${tstr(c.ty)} but initialized with ${tstr(lt)}`, v.pos);
      c.value = v.kind === 'unary' ? { kind: 'float', value: -v.e.value, text: '-' + v.e.text, pos: v.pos, ty: T.Float } : v;
      c.value.ty = c.ty;
    } catch (e) { report(e); }
  }
  for (const f of fns.values()) {
    if (f.tmpl) continue;
    try {
      const d = f.decl;
      for (const p of d.params) f.params.push({ name: p.name, ty: resolveType(p.type), pos: p.pos });
      if (d.ret) f.ret = resolveType(d.ret);
      for (const e of d.effects) {
        if (!EFFECTS.has(e.name)) fail('E0401', `unknown effect '${e.name}'`, e.pos, `known effects: ${[...EFFECTS].join(', ')}`);
        f.effects.add(e.name);
      }
      if (f.name === 'main' && (d.params.length || d.ret)) fail('E0311', `'main' must take no parameters and return nothing`, d.pos, 'declare it as `fn main() uses io { ... }`');
    } catch (e) { report(e); f.broken = true; }
  }

  // Pass 3: check function bodies.
  let cur = null, scopes = [], loops = [];

  const ctxs = []; // enclosing function contexts while checking an anonymous function
  const findIn = (sc, name) => {
    for (let i = sc.length - 1; i >= 0; i--) { const v = sc[i].get(name); if (v) return v; }
    return null;
  };
  // True if `name` is a variable visible here, without capturing it.
  const visible = (name) => !!findIn(scopes, name) || ctxs.some((c) => findIn(c.scopes, name));
  // Finds a local variable. Inside an anonymous function, a variable of an
  // enclosing function is captured by value (it must be immutable).
  const lookup = (name, pos) => findIn(scopes, name) || capture(ctxs.length - 1, name, cur, scopes, pos);
  function capture(level, name, intoCur, intoScopes, pos) {
    if (level < 0) return null;
    const c = ctxs[level];
    const outer = findIn(c.scopes, name) || capture(level - 1, name, c.cur, c.scopes, pos);
    if (!outer) return null;
    if (outer.mut) {
      fail('E0317', `anonymous function cannot use mutable variable '${name}' from the enclosing function`, pos ?? intoCur.decl.pos,
        `functions capture variables by value: copy it first (let ${name}_now = ${name}) and use the copy, or pass it as a parameter`);
    }
    const local = { id: intoCur.locals.length, name, ty: outer.ty, mut: false };
    intoCur.locals.push(outer.ty);
    intoCur.captures.push({ outer: outer.id, inner: local.id });
    intoScopes[0].set(name, local);
    return local;
  }
  function declare(name, ty, mut, pos) {
    const local = { id: cur.locals.length, name, ty, mut };
    cur.locals.push(ty);
    if (name === '_') return local;
    if (name.startsWith('__') && !cur.prelude) fail('E0206', `names starting with '__' are reserved for the compiler`, pos);
    if (visible(name)) fail('E0202', `'${name}' is already defined in this function; shadowing is not allowed`, pos, `pick a different name, or assign to the existing variable (declare it with 'var' to make it mutable)`);
    // Prelude locals are exempt: user declarations must never break the prelude.
    // Functions live in their own namespace (a name followed by `(` is always a
    // function), so a local may share a name with a function such as `max` or `count`.
    let g = cur.prelude ? null : globalKind(qualify(name, pos.file));
    if (g === 'function' || g === 'built-in function') g = null;
    if (g) fail('E0202', `'${name}' would shadow a ${g} of the same name`, pos, 'pick a different variable name');
    scopes[scopes.length - 1].set(name, local);
    return local;
  }
  function needEffect(eff, pos, what) {
    if (!cur.effects.has(eff)) {
      fail('E0400', `'${what}' requires the '${eff}' effect, but function '${cur.name}' does not declare it`, pos,
        `add 'uses ${[...cur.effects, eff].join(', ')}' to the signature of '${cur.name}' (after the return type)`);
    }
  }
  function mismatch(want, got, pos, what) {
    let hint = null;
    if (want.k === 'float' && got.k === 'int') hint = 'convert explicitly with Float(x), or write the literal with a decimal point (e.g. 1.0)';
    else if (want.k === 'int' && got.k === 'float') hint = 'convert explicitly with Int(x) (truncates toward zero)';
    else if (want.k === 'str' && (got.k === 'int' || got.k === 'float' || got.k === 'bool')) hint = 'convert explicitly with Str(x)';
    else if (want.k === 'opt' && same(want.inner, got)) hint = 'wrap the value: some(x)';
    else if (got.k === 'opt' && same(got.inner, want)) hint = 'unwrap the optional with `x ?? default`, `unwrap(x)` or a `match`';
    else if (want.k === 'res' && same(want.inner, got)) hint = 'wrap the value: ok(x)';
    else if (got.k === 'res' && same(got.inner, want)) hint = 'this is a result (T!): use `try x` to propagate the error, or handle both cases with `match x { ok(v) { ... } err(e) { ... } }`';
    else if (want.k === 'bool' && got.k === 'int') hint = 'Int is not implicitly a Bool; compare explicitly, e.g. `x != 0`';
    fail('E0300', `${what || 'type mismatch'}: expected ${tstr(want)}, found ${tstr(got)}`, pos, hint);
  }

  // val: check an expression that must produce a value of type `want` (if given).
  function val(e, want, allowNever = false) {
    const t = expr(e, want);
    if (t.k === 'unit') fail('E0314', 'this expression does not produce a value', e.pos, 'the called function has no return type');
    if (t.k === 'never' && !allowNever) fail('E0314', 'this expression never produces a value (it always stops the program)', e.pos, 'use panic(...) as a statement, after `return`, or on the right of `??`');
    if (want && !ok(t, want)) mismatch(want, t, e.pos);
    return t;
  }

  // ---- modules: a file imported `as m` declares m.name. Inside that file a global
  // name refers to the file's own declaration first; elsewhere it is written m.name.
  const qualify = (name, file) => {
    const m = mods.get(file) ?? '';
    return m && globalKind(`${m}.${name}`) ? `${m}.${name}` : name;
  };
  const isModule = (name) => name !== '' && [...mods.values()].includes(name);
  // Rewrites `m.name` and module-local global names into their full names.
  function canon(e) {
    if (e.kind === 'ident') {
      if (!visible(e.name)) e.name = qualify(e.name, e.pos.file);
    } else if (e.kind === 'field') {
      const b = e.e;
      if (b.kind === 'ident') {
        // a declaration of that name (an enum, for `Enum.Variant`) comes before a module name
        if (!visible(b.name) && isModule(b.name) && !globalKind(qualify(b.name, b.pos.file))) { e.kind = 'ident'; e.name = `${b.name}.${e.name}`; delete e.e; return; }
        canon(b);
      } else if (b.kind === 'field') canon(b); // m.Enum.Variant
    }
  }

  // A function value checked against an expected function type takes that type (effect subtyping, section 7).
  const widenFn = (it, w) => (w && w.k === 'fn' && it.k === 'fn' ? w : it);
  let depth = 0; // nesting of the expression being checked
  function expr(e, want) {
    if (e.pre) { e.pre = false; return e.ty; } // the receiver of a method call: already checked
    canon(e);
    if (depth >= 256) fail('E0101', 'code is nested too deeply (more than 256 levels)', e.pos, 'split deeply nested expressions or blocks into separate functions');
    depth++;
    let t;
    try { t = expr1(e, want); } finally { depth--; }
    e.ty = t;
    return t;
  }

  function expr1(e, want) {
    switch (e.kind) {
      case 'int': return T.Int;
      case 'float': return T.Float;
      case 'str': return T.Str;
      case 'bool': return T.Bool;
      case 'none':
        if (!want || want.k !== 'opt') fail('E0304', "cannot infer the type of 'none' here", e.pos, 'add a type annotation, e.g. `let x: Int? = none`');
        return want;
      case 'some': {
        const inner = val(e.e, want && want.k === 'opt' ? want.inner : undefined);
        if (inner.k === 'opt') fail('E0312', 'nested optional types (T??) are not supported', e.pos);
        return tOpt(widenFn(inner, want && want.k === 'opt' ? want.inner : undefined));
      }
      case 'ident': {
        const l = lookup(e.name, e.pos);
        if (l) { e.sym = { k: 'local', id: l.id }; return l.ty; }
        const c = consts.get(e.name);
        if (c) { e.sym = { k: 'const', value: c.value }; return c.ty; }
        if (generics.get(e.name)?.kind === 'fn') fail('E0318', `generic function '${e.name}' cannot be used as a value`, e.pos, `wrap it in an anonymous function with concrete types: fn(x: Int) -> Int { return ${e.name}(x) }`);
        const fv = fns.get(e.name);
        if (fv && e.name !== 'main' && !(e.name.startsWith('__') && !cur.prelude)) { // a named function used as a value
          e.sym = { k: 'fn', name: e.name };
          cur.calls.add(e.name);
          return { k: 'fn', params: fv.params.map((p) => p.ty), ret: fv.ret, effects: [...fv.effects].sort() };
        }
        if (fv || POLY.has(e.name) || FLOAT_FNS.has(e.name)) fail('E0302', `built-in function '${e.name}' cannot be used as a value`, e.pos, `wrap it: fn(x: T) -> U { return ${e.name}(x) }`);
        if (enums.has(e.name)) fail('E0302', `'${e.name}' is an enum type, not a value`, e.pos, `write ${e.name}.${enums.get(e.name).variants[0]?.name ?? 'Variant'}`);
        if (structs.has(e.name) || TYPE_NAMES.has(e.name)) fail('E0302', `'${e.name}' is a type, not a value`, e.pos);
        const names = [];
        for (const s of scopes) names.push(...s.keys());
        const sug = closest(e.name, [...names, ...consts.keys()]);
        fail('E0200', `undefined name '${e.name}'`, e.pos, sug ? `did you mean '${sug}'?` : 'declare it first with `let` or `var`');
      }
      case 'field': {
        if (e.e.kind === 'ident' && !visible(e.e.name) && generics.get(e.e.name)?.kind === 'enum') {
          const r = genericVariant(e, generics.get(e.e.name), e.name, null, want, e.pos);
          e.fk = 'variant'; e.enumName = r.ty.name; e.tag = r.tag;
          return r.ty;
        }
        if (e.e.kind === 'ident' && !visible(e.e.name) && enums.has(e.e.name)) {
          const en = enums.get(e.e.name);
          const tag = en.variants.findIndex((v) => v.name === e.name);
          if (tag < 0) unknownVariant(en, e.name, e.pos);
          if (en.variants[tag].fields.length) fail('E0301', `variant '${en.name}.${e.name}' has a payload and must be constructed with arguments`, e.pos, `write ${en.name}.${e.name}(${en.variants[tag].fields.map(tstr).join(', ')})`);
          e.fk = 'variant'; e.enumName = en.name; e.tag = tag;
          return { k: 'enum', name: en.name };
        }
        const bt = val(e.e);
        if (bt.k === 'err') return T.Err;
        if (bt.k !== 'struct') {
          let hint = null;
          if ((bt.k === 'array' || bt.k === 'str') && (e.name === 'len' || e.name === 'length' || e.name === 'size')) hint = 'use the built-in function len(x)';
          else if (bt.k === 'opt') hint = 'this is an optional; unwrap it first with `match`, `??` or unwrap(x)';
          fail('E0204', `type ${tstr(bt)} has no fields`, e.pos, hint);
        }
        const st = structs.get(bt.name);
        if (st.decl.prelude && !cur.prelude) fail('E0204', `the fields of built-in type ${st.name} are private`, e.pos, 'use the built-in functions for this type (map_get, map_set, map_len, ...)');
        const idx = st.fields.findIndex((f) => f.name === e.name);
        if (idx < 0) {
          const sug = closest(e.name, st.fields.map((f) => f.name));
          fail('E0204', `struct '${st.name}' has no field '${e.name}'`, e.pos, sug ? `did you mean '${sug}'?` : `fields: ${st.fields.map((f) => f.name).join(', ')}`);
        }
        e.fk = 'field'; e.structName = st.name; e.index = idx;
        return st.fields[idx].ty;
      }
      case 'index': {
        const bt = val(e.e);
        val(e.idx, T.Int);
        if (bt.k === 'err') return T.Err;
        if (bt.k === 'str') return T.Int;
        if (bt.k === 'array') return bt.elem;
        fail('E0303', `cannot index a value of type ${tstr(bt)}`, e.pos, 'only arrays [T] and Str (byte access) can be indexed');
      }
      case 'array': {
        if (e.elems.length === 0) {
          if (!want || want.k !== 'array') fail('E0304', 'cannot infer the element type of an empty array', e.pos, 'add a type annotation, e.g. `let xs: [Int] = []`');
          return want;
        }
        let et = want && want.k === 'array' ? want.elem : undefined;
        for (const el of e.elems) {
          const t = val(el, et);
          if (!et || et.k === 'never') et = t;
        }
        return tArr(et);
      }
      case 'repeat': {
        const et = val(e.value, want && want.k === 'array' ? want.elem : undefined);
        val(e.count, T.Int);
        return tArr(widenFn(et, want && want.k === 'array' ? want.elem : undefined));
      }
      case 'unary': {
        if (e.op === '!') { val(e.e, T.Bool); return T.Bool; }
        const t = val(e.e);
        if (t.k !== 'int' && t.k !== 'float' && t.k !== 'err') fail('E0303', `unary '-' requires Int or Float, found ${tstr(t)}`, e.pos);
        return t;
      }
      case 'binary': return binary(e, want);
      case 'call': return call(e, want);
      case 'lambda': return lambda(e);
      case 'try': {
        const t = val(e.e, want ? tRes(want) : undefined);
        if (t.k === 'err') return T.Err;
        if (t.k !== 'res') fail('E0303', `'try' requires a result (T!), found ${tstr(t)}`, e.pos, t.k === 'opt' ? 'for optionals use `x ?? default`, unwrap(x) or `match`' : null);
        if (cur.ret.k !== 'res') {
          fail('E0316', `'try' can only be used in a function that returns a result type`, e.pos,
            `change the return type of '${cur.name}' to '${cur.ret.k === 'unit' ? 'Bool' : tstr(cur.ret)}!', or handle the error here with \`match\``);
        }
        return t.inner;
      }
    }
    throw new Error('unknown expr kind ' + e.kind);
  }

  function unknownVariant(en, name, pos) {
    const sug = closest(name, en.variants.map((v) => v.name));
    fail('E0205', `enum '${en.name}' has no variant '${name}'`, pos, sug ? `did you mean '${en.name}.${sug}'?` : `variants: ${en.variants.map((v) => v.name).join(', ')}`);
  }

  function binary(e, want) {
    const op = e.op;
    if (op === '&&' || op === '||') { val(e.l, T.Bool); val(e.r, T.Bool); return T.Bool; }
    if (op === '??') {
      const lt = val(e.l, want && want.k !== 'opt' ? tOpt(want) : undefined); // T?? does not exist
      if (lt.k === 'err') { val(e.r); return T.Err; }
      if (lt.k !== 'opt') fail('E0303', `left side of '??' must be an optional, found ${tstr(lt)}`, e.l.pos);
      val(e.r, lt.inner, true);
      return lt.inner;
    }
    const lt = val(e.l);
    const rt = val(e.r, lt.k === 'err' || lt.k === 'never' ? undefined : lt);
    if (lt.k === 'err' || rt.k === 'err') return (op === '==' || op === '!=' || op === '<' || op === '<=' || op === '>' || op === '>=') ? T.Bool : T.Err;
    e.opty = lt.k;
    const bad = (allowed) => fail('E0303', `operator '${op}' is not defined for ${tstr(lt)}`, e.pos, allowed);
    switch (op) {
      case '+':
        if (lt.k === 'int' || lt.k === 'float' || lt.k === 'str') { if (lt.k === 'str') cur.calls.add('__str_concat'); return lt; }
        bad("'+' works on Int, Float and Str");
      case '-': case '*': case '/':
        if (lt.k === 'int' || lt.k === 'float') return lt;
        bad(`'${op}' works on Int and Float`);
      case '%': case '+%': case '-%': case '*%': case '&': case '|': case '^': case '<<': case '>>':
        if (lt.k === 'int') return lt;
        bad(`'${op}' works on Int only`);
      case '==': case '!=':
        if (lt.k === 'str') cur.calls.add('__str_eq');
        if (lt.k === 'int' || lt.k === 'float' || lt.k === 'bool' || lt.k === 'str') return T.Bool;
        if (lt.k === 'enum' && enums.get(lt.name).plain) return T.Bool;
        bad(lt.k === 'opt' ? 'optionals cannot be compared directly; use `match` or `??`' : "'==' works on Int, Float, Bool, Str and payload-free enums; compare struct fields individually or use `match`");
      case '<': case '<=': case '>': case '>=':
        if (lt.k === 'int' || lt.k === 'float') return T.Bool;
        bad(`'${op}' works on Int and Float`);
    }
    throw new Error('unknown op ' + op);
  }

  function positional(e, what) {
    for (const a of e.args) if (a.name) fail('E0315', `named arguments are only used for struct construction; ${what} takes positional arguments`, a.pos);
  }
  function argCount(e, n, sig) {
    if (e.args.length !== n) fail('E0301', `wrong number of arguments: expected ${n}, found ${e.args.length}`, e.pos, sig ? `signature: ${sig}` : null);
  }

  // Checks an anonymous function. Its body is a separate function context that
  // can read (capture by value) immutable variables of the enclosing functions.
  function lambda(e) {
    const lam = {
      name: `${cur.name}.fn@${e.pos.line}`, decl: e, prelude: cur.prelude, isLambda: true,
      params: [], ret: T.Unit, effects: new Set(), calls: cur.calls, intr: cur.intr, locals: [], captures: [],
    };
    for (const p of e.params) lam.params.push({ name: p.name, ty: resolveType(p.type), pos: p.pos });
    if (e.ret) lam.ret = resolveType(e.ret);
    for (const ef of e.effects) {
      if (!EFFECTS.has(ef.name)) fail('E0401', `unknown effect '${ef.name}'`, ef.pos, `known effects: ${[...EFFECTS].join(', ')}`);
      lam.effects.add(ef.name);
    }
    ctxs.push({ cur, scopes, loops });
    const before = errors.length;
    cur = lam; scopes = [new Map()]; loops = [];
    try {
      for (const p of lam.params) declare(p.name, p.ty, false, p.pos);
      block(e.body);
      if (errors.length === before && lam.ret.k !== 'unit' && !diverges(e.body)) {
        fail('E0306', `this function must return a value of type ${tstr(lam.ret)} on every path`, e.endPos, 'add a `return` at the end of the function (or in every branch)');
      }
    } finally {
      ({ cur, scopes, loops } = ctxs.pop());
    }
    e.lam = lam;
    return { k: 'fn', params: lam.params.map((p) => p.ty), ret: lam.ret, effects: [...lam.effects].sort() };
  }

  function callValue(e, ft) {
    positional(e, 'a function value');
    argCount(e, ft.params.length, tstr(ft));
    e.args.forEach((a, i) => val(a.value, ft.params[i]));
    for (const eff of ft.effects) needEffect(eff, e.pos, 'this function value');
    e.ck = 'closure';
    return ft.ret;
  }

  function call(e, want) {
    const c = e.callee;
    canon(c);
    if (c.kind === 'ident') { // a local variable holding a function takes precedence over a global function
      const lv = lookup(c.name, c.pos);
      if (lv && lv.ty.k === 'fn') { expr(c); return callValue(e, lv.ty); }
      if (lv && lv.ty.k === 'err') { // a value of unknown type (a type parameter in an uncalled generic): checked in each instance
        expr(c);
        for (const a of e.args) val(a.value, undefined, true);
        return T.Err;
      }
      // any other local of that name is not in the way: functions have their own
      // namespace, and inside a module the module's own function comes first
      c.name = qualify(c.name, c.pos.file);
    }
    if (c.kind === 'field' && c.e.kind === 'ident' && !visible(c.e.name) && generics.get(c.e.name)?.kind === 'enum') {
      const r = genericVariant(e, generics.get(c.e.name), c.name, e.args, want, c.pos);
      e.ck = 'variant'; e.enumName = r.ty.name; e.tag = r.tag;
      return r.ty;
    }
    if (c.kind === 'field' && c.e.kind === 'ident' && !visible(c.e.name) && enums.has(c.e.name)) {
      const en = enums.get(c.e.name);
      const tag = en.variants.findIndex((v) => v.name === c.name);
      if (tag < 0) unknownVariant(en, c.name, c.pos);
      const v = en.variants[tag];
      positional(e, 'an enum variant');
      if (v.fields.length === 0) fail('E0301', `variant '${en.name}.${v.name}' has no payload`, e.pos, `write ${en.name}.${v.name} without parentheses`);
      argCount(e, v.fields.length, `${en.name}.${v.name}(${v.fields.map(tstr).join(', ')})`);
      e.args.forEach((a, i) => val(a.value, v.fields[i]));
      e.ck = 'variant'; e.enumName = en.name; e.tag = tag;
      return { k: 'enum', name: en.name };
    }
    if (c.kind === 'field') {
      const bt = val(c.e);
      if (bt.k === 'err') { for (const a of e.args) val(a.value); return T.Err; }
      const st = bt.k === 'struct' ? structs.get(bt.name) : null;
      const idx = st && !(st.decl.prelude && !cur.prelude) ? st.fields.findIndex((f) => f.name === c.name) : -1;
      if (idx >= 0) { // a struct field holding a function
        c.fk = 'field'; c.structName = st.name; c.index = idx; c.ty = st.fields[idx].ty;
        if (c.ty.k === 'fn') return callValue(e, c.ty);
        fail('E0302', `a value of type ${tstr(c.ty)} is not callable`, e.pos, `'${c.name}' is a field of struct ${st.name}, not a function`);
      }
      // method call syntax: x.f(a, b) means f(x, a, b)
      c.e.pre = true;
      e.args.unshift({ name: null, value: c.e, pos: c.e.pos });
      e.callee = { kind: 'ident', name: c.name, pos: c.pos };
      return call(e, want);
    }
    if (c.kind !== 'ident') {
      const ct = val(c);
      if (ct.k === 'err') { for (const a of e.args) val(a.value); return T.Err; }
      if (ct.k === 'fn') return callValue(e, ct);
      fail('E0302', `a value of type ${tstr(ct)} is not callable`, e.pos, 'only named functions can be called');
    }
    const name = c.name;

    if (TYPE_NAMES.has(name)) { // conversions: TypeName(value)
      positional(e, 'a conversion');
      argCount(e, 1);
      const at = val(e.args[0].value);
      e.ck = 'conv';
      if (at.k === 'err') return T.Err;
      const key = `${at.k}>${name}`;
      const convs = { 'int>Float': 'i2f', 'float>Int': 'f2i', 'int>Str': 'i2s', 'float>Str': 'f2s', 'bool>Str': 'b2s' };
      e.conv = convs[key];
      if (!e.conv) {
        let hint = `supported conversions: Float(Int), Int(Float), Str(Int), Str(Float), Str(Bool)`;
        if (key === 'str>Int') hint = 'use parse_int(s), which returns Int? (none if the text is not a valid integer)';
        if (tstr(at) === name) hint = `the value is already of type ${name}; remove the conversion`;
        fail('E0303', `cannot convert ${tstr(at)} to ${name}`, e.pos, hint);
      }
      const helper = { i2s: '__int_to_str', f2s: '__float_to_str', b2s: '__bool_to_str' }[e.conv];
      if (helper) cur.calls.add(helper);
      return { Int: T.Int, Float: T.Float, Str: T.Str }[name];
    }

    if (generics.has(name)) {
      const g = generics.get(name);
      const env = new Map();
      if (name.startsWith('__') && !cur.prelude) fail('E0206', `'${name}' is internal to the compiler and cannot be used in user code`, e.pos);
      if (g.kind !== 'fn' && g.prelude && !cur.prelude) fail('E0206', `built-in type '${name}' cannot be constructed directly`, e.pos, name === 'Map' ? 'use map_new()' : null);
      if (g.kind === 'enum') fail('E0302', `'${name}' is an enum; construct a variant instead`, e.pos, `write ${name}.${g.variants[0]?.name ?? 'Variant'}(...)`);
      if (g.kind === 'struct') {
        const sig = `${name}(${g.fields.map((f) => f.name + ': ...').join(', ')})`;
        argCount(e, g.fields.length, sig);
        e.args.forEach((a, i) => {
          if (a.name !== g.fields[i].name) fail('E0315', `struct fields must be given by name, in declaration order: expected '${g.fields[i].name}:' here`, a.pos, `write ${sig}`);
        });
        bindFromWant(g, want, env);
        const ty = instType(g, inferArgs(e, g, g.fields.map((f) => f.type), env));
        e.ck = 'struct'; e.structName = ty.name;
        return ty;
      }
      positional(e, 'a function call');
      argCount(e, g.params.length, `fn ${name}<${g.tparams.join(', ')}>(${g.params.map((p) => p.name).join(', ')})`);
      if (want && g.ret) unify(g.ret, want, env, g.tparams);
      const f = instFn(g, inferArgs(e, g, g.params.map((p) => p.type), env), e.pos);
      for (const eff of f.effects) needEffect(eff, e.pos, name);
      cur.calls.add(f.name);
      e.ck = 'fn'; e.fname = f.name;
      return f.ret;
    }
    if (structs.has(name)) {
      const st = structs.get(name);
      if (st.decl.prelude && !cur.prelude) fail('E0206', `built-in type '${name}' cannot be constructed directly`, e.pos, name === 'NetConn' ? 'connections are opened with net_connect(host, port, timeout_ms)' : null);
      const sig = `${name}(${st.fields.map((f) => `${f.name}: ${tstr(f.ty)}`).join(', ')})`;
      argCount(e, st.fields.length, sig);
      e.args.forEach((a, i) => {
        const f = st.fields[i];
        if (a.name !== f.name) fail('E0315', `struct fields must be given by name, in declaration order: expected '${f.name}:' here`, a.pos, `write ${sig}`);
        val(a.value, f.ty);
      });
      e.ck = 'struct'; e.structName = name;
      return { k: 'struct', name };
    }
    if (enums.has(name)) fail('E0302', `'${name}' is an enum; construct a variant instead`, e.pos, `write ${name}.${enums.get(name).variants[0]?.name ?? 'Variant'}(...)`);

    if (POLY.has(name)) {
      positional(e, `'${name}'`);
      e.ck = 'builtin'; e.bname = name;
      switch (name) {
        case 'len': {
          argCount(e, 1, 'len(x: Str | [T]) -> Int');
          const t = val(e.args[0].value);
          if (t.k !== 'str' && t.k !== 'array' && t.k !== 'err') fail('E0303', `len() requires a Str or an array, found ${tstr(t)}`, e.pos);
          return T.Int;
        }
        case 'push': {
          argCount(e, 2, 'push(a: [T], value: T)');
          const t = val(e.args[0].value);
          if (t.k === 'err') { val(e.args[1].value); return T.Unit; }
          if (t.k !== 'array') fail('E0303', `push() requires an array as its first argument, found ${tstr(t)}`, e.pos);
          val(e.args[1].value, t.elem);
          return T.Unit;
        }
        case 'pop': {
          argCount(e, 1, 'pop(a: [T]) -> T');
          const t = val(e.args[0].value);
          if (t.k === 'err') return T.Err;
          if (t.k !== 'array') fail('E0303', `pop() requires an array, found ${tstr(t)}`, e.pos);
          return t.elem;
        }
        case 'ok': {
          argCount(e, 1, 'ok(value: T) -> T!');
          const t = val(e.args[0].value, want && want.k === 'res' ? want.inner : undefined);
          return tRes(widenFn(t, want && want.k === 'res' ? want.inner : undefined));
        }
        case 'err': {
          argCount(e, 1, 'err(message: Str) -> T!');
          val(e.args[0].value, T.Str);
          if (!want || want.k !== 'res') fail('E0304', 'cannot infer the result type of err(...) here', e.pos, 'use it where a result type is expected, e.g. `return err("...")` in a function returning T!, or `let r: Int! = err("...")`');
          return want;
        }
        case 'unwrap': {
          argCount(e, 1, 'unwrap(x: T?) -> T');
          const t = val(e.args[0].value);
          if (t.k === 'err') return T.Err;
          if (t.k === 'res') { cur.calls.add('__panic_store'); return t.inner; }
          if (t.k !== 'opt') fail('E0303', `unwrap() requires an optional (T?) or a result (T!), found ${tstr(t)}`, e.pos);
          return t.inner;
        }
        case 'panic': {
          argCount(e, 1, 'panic(message: Str)');
          val(e.args[0].value, T.Str);
          cur.calls.add('__panic_store');
          return T.Never;
        }
        case 'exit': {
          argCount(e, 1, 'exit(code: Int) uses env');
          val(e.args[0].value, T.Int);
          needEffect('env', e.pos, 'exit');
          cur.intr.add('__exit');
          return T.Never;
        }
        case 'assert': {
          argCount(e, 2, 'assert(condition: Bool, message: Str)');
          val(e.args[0].value, T.Bool);
          val(e.args[1].value, T.Str);
          cur.calls.add('__panic_store');
          return T.Unit;
        }
      }
    }
    if (FLOAT_FNS.has(name)) {
      positional(e, `'${name}'`);
      argCount(e, 1, `${name}(x: Float) -> Float`);
      val(e.args[0].value, T.Float);
      e.ck = 'builtin'; e.bname = name;
      return T.Float;
    }
    if (Object.hasOwn(INTR, name)) {
      if (!cur.prelude) fail('E0206', `'${name}' is a compiler intrinsic and cannot be used in user code`, e.pos);
      const sig = INTR[name];
      argCount(e, sig.params.length);
      e.args.forEach((a, i) => val(a.value, sig.params[i]));
      if (sig.effect) needEffect(sig.effect, e.pos, name);
      cur.intr.add(name);
      e.ck = 'intr'; e.bname = name;
      return sig.ret;
    }
    const f = fns.get(name);
    if (!f || (name.startsWith('__') && !cur.prelude)) {
      const sug = closest(name, [...fns.keys(), ...POLY, ...FLOAT_FNS, ...structs.keys()]);
      fail('E0200', `undefined function '${name}'`, e.pos, name === 'length' || name === 'size' || name === 'count' ? 'use the built-in function len(x)' : sug ? `did you mean '${sug}'?` : visible(name) ? `'${name}' is a variable that does not hold a function` : null);
    }
    const sig = `fn ${name}(${f.params.map((p) => `${p.name}: ${tstr(p.ty)}`).join(', ')})${f.ret.k === 'unit' ? '' : ' -> ' + tstr(f.ret)}`;
    positional(e, 'a function call');
    if (name === 'main') fail('E0302', "'main' is the program entry point and cannot be called", e.pos);
    argCount(e, f.params.length, sig);
    e.args.forEach((a, i) => val(a.value, f.params[i].ty));
    for (const eff of f.effects) needEffect(eff, e.pos, name);
    cur.calls.add(name);
    e.ck = 'fn'; e.fname = name;
    return f.ret;
  }

  function block(stmts) {
    scopes.push(new Map());
    for (const s of stmts) {
      try { stmt(s); } catch (e) { report(e); s.failed = true; }
    }
    scopes.pop();
  }

  function stmt(s) {
    switch (s.kind) {
      case 'let': {
        let ty;
        try {
          const want = s.type ? resolveType(s.type) : undefined;
          ty = val(s.init, want);
          if (want) ty = want;
          if (ty.k === 'never') ty = T.Err;
        } catch (e) {
          // Declare the name anyway so later uses do not cascade into more errors.
          try { if (s.name !== '_') declare(s.name, T.Err, s.mut, s.pos); } catch { /* ignore */ }
          throw e;
        }
        s.local = declare(s.name, ty, s.mut, s.pos).id;
        return;
      }
      case 'assign': {
        const t = s.target;
        let tt;
        if (t.kind === 'ident') {
          const l = lookup(t.name, t.pos);
          if (!l) {
            expr(t); // reports an undefined name; otherwise it names a constant or a function
            fail('E0307', `cannot assign to '${t.name}': it is not a variable`, s.pos, 'only variables declared with `var` can be assigned');
          }
          if (!l.mut) fail('E0307', `cannot assign to '${t.name}': it is immutable`, s.pos, `declare it with 'var ${t.name} = ...' instead of 'let' to allow reassignment`);
          tt = expr(t);
        } else if (t.kind === 'index') {
          tt = expr(t);
          if (t.e.ty.k === 'str') fail('E0307', 'strings are immutable; their bytes cannot be assigned', s.pos, 'build a new string, e.g. with bytes()/from_bytes() or concatenation');
        } else {
          tt = expr(t);
          if (t.fk !== 'field') fail('E0307', 'invalid assignment target', s.pos);
          const f = structs.get(t.structName).fields[t.index];
          if (!f.mut) fail('E0307', `cannot assign to field '${f.name}': it is immutable`, s.pos, `declare the field as 'var ${f.name}: ${tstr(f.ty)}' in struct '${t.structName}' to make it mutable`);
        }
        if (s.op === '=') { val(s.value, tt); return; }
        const vt = val(s.value, tt);
        if (tt.k === 'err' || vt.k === 'err') return;
        const bop = s.op[0];
        const okOp = tt.k === 'int' || (tt.k === 'float' && bop !== '%') || (tt.k === 'str' && bop === '+');
        if (!okOp) fail('E0303', `operator '${s.op}' is not defined for ${tstr(tt)}`, s.pos);
        if (tt.k === 'str') cur.calls.add('__str_concat');
        s.opty = tt.k;
        return;
      }
      case 'if':
        val(s.cond, T.Bool);
        block(s.then);
        if (s.else) block(s.else);
        return;
      case 'while':
        val(s.cond, T.Bool);
        loops.push(s);
        block(s.body);
        loops.pop();
        return;
      case 'for': {
        val(s.from, T.Int);
        val(s.to, T.Int);
        scopes.push(new Map());
        try {
          s.local = declare(s.name, T.Int, false, s.pos).id;
          loops.push(s);
          try { block(s.body); } finally { loops.pop(); }
        } finally { scopes.pop(); }
        return;
      }
      case 'forin': {
        const it = val(s.iter);
        if (it.k !== 'array' && it.k !== 'err') fail('E0303', `'for ... in' requires an array or a range 'a..b', found ${tstr(it)}`, s.iter.pos, it.k === 'str' ? 'iterate over bytes with `for i in 0..len(s) { let b = s[i] }`' : it.k === 'int' ? 'to count, write `for i in 0..n`' : null);
        scopes.push(new Map());
        try {
          s.local = declare(s.name, it.k === 'err' ? T.Err : it.elem, false, s.pos).id;
          loops.push(s);
          try { block(s.body); } finally { loops.pop(); }
        } finally { scopes.pop(); }
        return;
      }
      case 'return': {
        if (cur.ret.k === 'unit') {
          if (s.value) fail('E0300', `function '${cur.name}' has no return type but returns a value`, s.value.pos, `add a return type: fn ${cur.name}(...) -> Type`);
        } else {
          if (!s.value) fail('E0300', `function '${cur.name}' must return a value of type ${tstr(cur.ret)}`, s.pos);
          val(s.value, cur.ret, true);
        }
        return;
      }
      case 'break': case 'continue':
        if (!loops.length) fail('E0310', `'${s.kind}' used outside of a loop`, s.pos);
        if (s.kind === 'break') loops[loops.length - 1].hasBreak = true;
        return;
      case 'match': return match(s);
      case 'expr': {
        const t = expr(s.expr);
        if (t.k !== 'unit' && t.k !== 'never' && t.k !== 'err') {
          fail('E0305', `unused value of type ${tstr(t)}`, s.expr.pos, 'results must be used; to discard explicitly write `let _ = ...`');
        }
        return;
      }
    }
    throw new Error('unknown stmt kind ' + s.kind);
  }

  function match(s) {
    const st = val(s.subject);
    if (st.k === 'err') { for (const a of s.arms) block(a.body); return; }
    if (!s.arms.length) fail('E0308', 'match has no arms', s.pos);
    const armBody = (a, binds) => {
      scopes.push(new Map());
      try {
        a.locals = binds.map(([name, ty, pos]) => (name === '_' ? null : declare(name, ty, false, pos).id));
        block(a.body);
      } finally { scopes.pop(); }
    };
    let sawWild = false;
    const wildLast = (a) => { if (sawWild) fail('E0309', "unreachable match arm after '_'", a.pat.pos, "the wildcard arm '_' must be last"); };
    if (st.k === 'enum') {
      const en = enums.get(st.name);
      const seen = new Set();
      for (const a of s.arms) {
        const pt = a.pat;
        wildLast(a);
        if (pt.k === 'wild') { sawWild = true; armBody(a, []); continue; }
        if (pt.k !== 'variant') fail('E0300', `pattern does not match type ${tstr(st)}`, pt.pos, `use patterns of the form ${en.name}.Variant`);
        if (pt.enum !== (en.tmpl ?? en.name)) fail('E0300', `pattern is for enum '${pt.enum}' but the matched value has type ${en.name}`, pt.pos);
        const tag = en.variants.findIndex((v) => v.name === pt.variant);
        if (tag < 0) unknownVariant(en, pt.variant, pt.pos);
        if (seen.has(tag)) fail('E0309', `duplicate match arm for '${en.name}.${pt.variant}'`, pt.pos);
        seen.add(tag);
        const v = en.variants[tag];
        if (pt.binds.length !== v.fields.length) {
          fail('E0301', `pattern '${en.name}.${v.name}' must bind ${v.fields.length} value(s), found ${pt.binds.length}`, pt.pos,
            `write ${en.name}.${v.name}${v.fields.length ? '(' + v.fields.map((_, i) => 'v' + i).join(', ') + ')' : ''}; use '_' to ignore a value`);
        }
        a.tag = tag;
        armBody(a, pt.binds.map((b, i) => [b.name, v.fields[i], b.pos]));
      }
      if (!sawWild && seen.size < en.variants.length) {
        const missing = en.variants.filter((_, i) => !seen.has(i));
        fail('E0308', `match is not exhaustive: missing ${missing.map((v) => `${en.name}.${v.name}`).join(', ')}`, s.pos,
          `add arms: ${missing.map((v) => `${en.name}.${v.name}${v.fields.length ? '(' + v.fields.map((_, i) => 'v' + i).join(', ') + ')' : ''} { ... }`).join('  ')}  — or a wildcard arm: _ { ... }`);
      }
      s.mk = en.plain ? 'tag' : 'enum';
      s.enumName = en.name;
      return;
    }
    if (st.k === 'opt') {
      let some = false, none = false;
      for (const a of s.arms) {
        const pt = a.pat;
        wildLast(a);
        if (pt.k === 'wild') { sawWild = true; armBody(a, []); }
        else if (pt.k === 'some') {
          if (some) fail('E0309', "duplicate match arm for 'some'", pt.pos);
          some = true;
          armBody(a, [[pt.bind, st.inner, pt.pos]]);
        } else if (pt.k === 'none') {
          if (none) fail('E0309', "duplicate match arm for 'none'", pt.pos);
          none = true;
          armBody(a, []);
        } else fail('E0300', `pattern does not match type ${tstr(st)}`, pt.pos, 'an optional is matched with `some(x) { ... }` and `none { ... }`');
      }
      if (!sawWild && !(some && none)) fail('E0308', `match is not exhaustive: missing '${some ? 'none' : 'some(x)'}'`, s.pos, `add the arm: ${some ? 'none { ... }' : 'some(x) { ... }'}`);
      s.mk = 'opt';
      return;
    }
    if (st.k === 'res') {
      let okArm = false, errArm = false;
      for (const a of s.arms) {
        const pt = a.pat;
        wildLast(a);
        if (pt.k === 'wild') { sawWild = true; armBody(a, []); }
        else if (pt.k === 'ok') {
          if (okArm) fail('E0309', "duplicate match arm for 'ok'", pt.pos);
          okArm = true;
          armBody(a, [[pt.bind, st.inner, pt.pos]]);
        } else if (pt.k === 'err') {
          if (errArm) fail('E0309', "duplicate match arm for 'err'", pt.pos);
          errArm = true;
          armBody(a, [[pt.bind, T.Str, pt.pos]]);
        } else fail('E0300', `pattern does not match type ${tstr(st)}`, pt.pos, 'a result is matched with `ok(v) { ... }` and `err(e) { ... }`');
      }
      if (!sawWild && !(okArm && errArm)) fail('E0308', `match is not exhaustive: missing '${okArm ? 'err(e)' : 'ok(v)'}'`, s.pos, `add the arm: ${okArm ? 'err(e) { ... }' : 'ok(v) { ... }'}`);
      s.mk = 'res';
      return;
    }
    fail('E0303', `'match' requires an enum, optional (T?) or result (T!) value, found ${tstr(st)}`, s.subject.pos, 'use if / else if chains for other types');
  }

  // A statement list "diverges" if control can never reach its end.
  const diverges = (stmts) => stmts.some(divergesStmt);
  function divergesStmt(s) {
    switch (s.kind) {
      case 'return': return true;
      case 'expr': return s.expr.ty?.k === 'never';
      case 'if': return !!s.else && diverges(s.then) && diverges(s.else);
      case 'match': return s.arms.length > 0 && s.arms.every((a) => diverges(a.body));
      case 'while': return s.cond.kind === 'bool' && s.cond.value === true && !s.hasBreak;
      default: return false;
    }
  }

  const checked = new Set();
  function checkBody(f) {
    cur = f; scopes = [new Map()]; loops = []; depth = 0;
    tenv = f.tenv ?? null;
    lenient = !!f.unknownArgs;
    const firstError = errors.length;
    try {
      for (const p of f.params) declare(p.name, p.ty, false, p.pos);
    } catch (e) { report(e); return; }
    const before = errors.length;
    block(f.decl.body);
    if (errors.length === before && f.ret.k !== 'unit' && !diverges(f.decl.body)) {
      errors.push(new InkError('E0306', `function '${f.name}' must return a value of type ${tstr(f.ret)} on every path`, f.decl.endPos,
        'add a `return` at the end of the function (or in every branch)'));
    }
    if (f.tmpl && !f.unknownArgs) for (let i = firstError; i < errors.length; i++) errors[i].message += ` (in ${f.name})`;
  }
  // Functions (including generic instances created along the way) are checked once each.
  function checkAll() {
    for (const f of fns.values()) {
      if (checked.has(f) || f.broken) continue;
      checked.add(f);
      checkBody(f);
    }
  }
  checkAll();
  // A generic function that is never called has no concrete instance. It is still
  // checked once with unknown type arguments, which finds every error that does
  // not depend on the type arguments (undefined names, wrong arity, effects, ...).
  for (const g of generics.values()) {
    if (g.prelude || calledGenerics.has(g.name)) continue;
    if (g.kind !== 'fn') { // a generic type that is never used: its field types are still checked
      const env = new Map(g.tparams.map((tp) => [tp, T.Err]));
      const types = g.kind === 'struct' ? g.fields.map((f) => f.type) : g.variants.flatMap((v) => v.fields);
      for (const node of types) { try { withEnv(env, () => resolveType(node)); } catch (e) { report(e); } }
      continue;
    }
    try { instFn(g, g.tparams.map(() => T.Err), g.pos); } catch (e) { report(e); }
  }
  checkAll();
  tenv = null; lenient = false;

  // The same template error can be found once per instantiation: report it once.
  const seenErr = new Set();
  for (let i = 0; i < errors.length; i++) {
    const e = errors[i];
    const key = `${e.file}:${e.line}:${e.col}:${e.code}`;
    if (seenErr.has(key)) { errors.splice(i--, 1); continue; }
    seenErr.add(key);
  }
  errors.sort((a, b) => a.line - b.line || a.col - b.col);
  return { structs, enums, fns, consts, errors };
}
