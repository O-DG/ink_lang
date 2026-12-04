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
import "check_body.ink"

fn js_runtime() -> Str {
  let lines = [
    "",
    "const buffer = new ArrayBuffer(65536);",
    "const mem = new Uint8Array(buffer), dv = new DataView(buffer);",
    "const tk = { value: 0 }, tl = { value: 0 };",
    // An Int is a JavaScript number while it fits exactly (up to 2^53 - 1 in size)
    // and a BigInt beyond that; every operation returns this canonical form, so
    // `===` compares Ints and the common case never allocates.
    "const MIN = -(2n ** 63n), MAX = 2n ** 63n - 1n, SMAX = 9007199254740991, BMAX = 9007199254740991n;",
    "let ul = 0;",
    "function trap(kind, line) { tk.value = kind; tl.value = line || ul; const e = new Error('ink trap'); e.inkTrap = true; throw e; }",
    "function nrm(v) { return v >= -BMAX && v <= BMAX ? Number(v) : v; }",
    "function ckb(v, line) { if (v < MIN || v > MAX) trap(1, line); return nrm(v); }",
    "function wrap(v) { return nrm(BigInt.asIntN(64, v)); }",
    "function add(a, b, line) { if (typeof a === 'number' && typeof b === 'number') { const r = a + b; if (r >= -SMAX && r <= SMAX) return r; } return ckb(BigInt(a) + BigInt(b), line); }",
    "function sub(a, b, line) { if (typeof a === 'number' && typeof b === 'number') { const r = a - b; if (r >= -SMAX && r <= SMAX) return r; } return ckb(BigInt(a) - BigInt(b), line); }",
    "function mul(a, b, line) { if (typeof a === 'number' && typeof b === 'number') { const r = a * b; if (r >= -SMAX && r <= SMAX) return r + 0; } return ckb(BigInt(a) * BigInt(b), line); }",
    "function neg(a, line) { return typeof a === 'number' ? 0 - a : ckb(-a, line); }",
    "function wadd(a, b) { if (typeof a === 'number' && typeof b === 'number') { const r = a + b; if (r >= -SMAX && r <= SMAX) return r; } return wrap(BigInt(a) + BigInt(b)); }",
    "function wsub(a, b) { if (typeof a === 'number' && typeof b === 'number') { const r = a - b; if (r >= -SMAX && r <= SMAX) return r; } return wrap(BigInt(a) - BigInt(b)); }",
    "function wmul(a, b) { if (typeof a === 'number' && typeof b === 'number') { const r = a * b; if (r >= -SMAX && r <= SMAX) return r + 0; } return wrap(BigInt(a) * BigInt(b)); }",
    "function div(a, b, line) { if (typeof a === 'number' && typeof b === 'number') { if (b === 0) trap(2, line); return (a - a % b) / b + 0; } b = BigInt(b); if (b === 0n) trap(2, line); return ckb(BigInt(a) / b, line); }",
    "function rem(a, b, line) { if (typeof a === 'number' && typeof b === 'number') { if (b === 0) trap(2, line); return a % b + 0; } b = BigInt(b); if (b === 0n) trap(2, line); return nrm(BigInt(a) % b); }",
    "function band(a, b) { if (typeof a === 'number' && typeof b === 'number' && (a | 0) === a && (b | 0) === b) return a & b; return nrm(BigInt(a) & BigInt(b)); }",
    "function bor(a, b) { if (typeof a === 'number' && typeof b === 'number' && (a | 0) === a && (b | 0) === b) return a | b; return nrm(BigInt(a) | BigInt(b)); }",
    "function bxor(a, b) { if (typeof a === 'number' && typeof b === 'number' && (a | 0) === a && (b | 0) === b) return a ^ b; return nrm(BigInt(a) ^ BigInt(b)); }",
    "function shl(a, b, line) { if (!(b >= 0 && b <= 63)) trap(7, line); if (typeof a === 'number') { const r = a * Math.pow(2, b); if (r >= -SMAX && r <= SMAX) return r; } return wrap(BigInt(a) << BigInt(b)); }",
    "function shr(a, b, line) { if (!(b >= 0 && b <= 63)) trap(7, line); if (typeof a === 'number') return Math.floor(a / Math.pow(2, b)); return nrm(BigInt(a) >> BigInt(b)); }",
    "function inc(i) { return typeof i === 'number' && i < SMAX ? i + 1 : nrm(BigInt(i) + 1n); }",
    "function f2i(x, line) { if (!(x >= -9223372036854775808 && x < 9223372036854775808)) trap(9, line); const t = Math.trunc(x); return t >= -SMAX && t <= SMAX ? t + 0 : BigInt(t); }",
    "function idx(a, i, line) { if (typeof i !== 'number' || i < 0 || i >= a.length) trap(3, line); return a[i]; }",
    "function sidx(s, i, line) { if (typeof i !== 'number' || i < 0 || i >= s.length) trap(3, line); return s[i]; }",
    "function setIdx(a, i, v, line) { if (typeof i !== 'number' || i < 0 || i >= a.length) trap(3, line); a[i] = v; }",
    "function pop(a, line) { if (a.length === 0) trap(4, line); return a.pop(); }",
    "function rep(v, n, line) { if (typeof n !== 'number' || n < 0 || n > 0x7ffffff0) trap(8, line); try { return new Array(Number(n)).fill(v); } catch (e) { trap(8, line); } }",
    "function strNew(n, line) { if (typeof n !== 'number' || n < 0 || n > 0x7ffffff0) trap(8, line); try { return new Uint8Array(Number(n)); } catch (e) { trap(8, line); } }",
    "function unwrapOpt(x, line) { if (x === null) trap(5, line); return x; }",
    "const fb = new DataView(new ArrayBuffer(8));",
    "function bits(x) { fb.setFloat64(0, x, true); return nrm(fb.getBigInt64(0, true)); }",
    "function fromBits(b) { fb.setBigInt64(0, BigInt.asIntN(64, BigInt(b)), true); return fb.getFloat64(0, true); }",
    "function inStr(s) { if (typeof s === 'string') return new TextEncoder().encode(s); if (!(s instanceof Uint8Array)) throw new TypeError('expected a string or Uint8Array for a Str argument'); return s; }",
    "class TryErr { constructor(e) { this.e = e; } }",
    "function tryv(r) { if (r.e !== null) throw new TryErr(r.e); return r.v; }",
    ""
  ]
  return join(lines, "\n")
}

struct JGen {
  ck: Checker
  str_consts: [Str]
  str_keys: Map<Str>
  idents: Map<Str>
  var lambda_count: Int
}

struct JFn {
  g: JGen
  f: FnInfo
  prefix: Str                   // keeps the variable names of nested anonymous functions distinct
  tmps: [Str]
  out: [Str]
  var ind: Str
  var uses_try: Bool
}

fn js_str_const(g: JGen, s: Str) -> Str {
  let parts: [Str] = []
  for i in 0..len(s) { push(parts, Str(s[i])) }
  let key = join(parts, ",")
  match map_get(g.str_keys, key) {
    some(name) { return name }
    none { }
  }
  let name = "S" + Str(len(g.str_consts))
  map_set(g.str_keys, key, name)
  push(g.str_consts, "const " + name + " = new Uint8Array([" + key + "]);")
  return name
}

fn js_word_char(c: Int) -> Bool {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// JavaScript identifier for an Ink name (generic instances contain characters like '<').
fn js_ident(g: JGen, n: Str) -> Str {
  match map_get(g.idents, n) {
    some(v) { return v }
    none { }
  }
  var plain = len(n) > 0
  let b: [Int] = []
  for i in 0..len(n) {
    if js_word_char(n[i]) {
      push(b, n[i])
    } else {
      plain = false
      push(b, '_')
    }
  }
  var v = n
  if !plain { v = from_bytes(b) + "$" + Str(map_len(g.idents)) }
  map_set(g.idents, n, v)
  return v
}

fn js_fname(g: JGen, n: Str) -> Str { return "f_" + js_ident(g, n) }

fn js_tmp(w: JFn) -> Str {
  let t = w.prefix + "t" + Str(len(w.tmps))
  push(w.tmps, t)
  return t
}

// Values crossing the boundary of an exported function. Outside, an Int is a
// BigInt (a whole number is accepted too) and a Str may be given as a JavaScript
// string; arrays and optionals are converted element by element.
fn js_crosses(t: Type) -> Bool {
  let k = tk(t)
  if k == K_INT || k == K_STR { return true }
  if k == K_ARRAY || k == K_OPT { return js_crosses(inner_of(t)) }
  return false
}

fn js_in(t: Type, x: Str) -> Str {
  let k = tk(t)
  if k == K_INT { return "nrm(BigInt.asIntN(64, BigInt(" + x + ")))" }
  if k == K_STR { return "inStr(" + x + ")" }
  if k == K_ARRAY && js_crosses(inner_of(t)) { return "Array.from(" + x + ", (v) => " + js_in(inner_of(t), "v") + ")" }
  if k == K_OPT && js_crosses(inner_of(t)) { return "((o) => o === null || o === undefined ? null : " + js_in(inner_of(t), "o") + ")(" + x + ")" }
  return x
}

fn js_has_int(t: Type) -> Bool {
  let k = tk(t)
  if k == K_INT { return true }
  if k == K_ARRAY || k == K_OPT { return js_has_int(inner_of(t)) }
  return false
}

fn js_out(t: Type, x: Str) -> Str {
  let k = tk(t)
  if k == K_INT { return "BigInt(" + x + ")" }
  if k == K_ARRAY && js_has_int(inner_of(t)) { return x + ".map((v) => " + js_out(inner_of(t), "v") + ")" }
  if k == K_OPT && js_has_int(inner_of(t)) { return "((o) => o === null ? null : " + js_out(inner_of(t), "o") + ")(" + x + ")" }
  return x
}

fn js_local(w: JFn, id: Int) -> Str { return w.prefix + "l" + Str(id) }

fn js_loc(w: JFn, pos: Pos) -> Str {
  if w.f.prelude { return "0" }
  return Str(min(pos.line, 1048575) + max(pos.file - 1, 0) * 1048576)
}

// A Float literal as JavaScript: the source digits without leading zeros
// (strict mode rejects `007.5`).
fn js_float(text: Str) -> Str {
  var neg = false
  var i = 0
  if len(text) > 0 && text[0] == '-' {
    neg = true
    i = 1
  }
  while i + 1 < len(text) && text[i] == '0' && text[i + 1] >= '0' && text[i + 1] <= '9' { i += 1 }
  let body = substr(text, i, len(text))
  if neg { return "(-" + body + ")" }
  return body
}

fn js_int_op(o: Str, a: Str, b: Str, line: Str) -> Str {
  if o == "+" { return "add(" + a + ", " + b + ", " + line + ")" }
  if o == "-" { return "sub(" + a + ", " + b + ", " + line + ")" }
  if o == "*" { return "mul(" + a + ", " + b + ", " + line + ")" }
  if o == "/" { return "div(" + a + ", " + b + ", " + line + ")" }
  if o == "%" { return "rem(" + a + ", " + b + ", " + line + ")" }
  if o == "+%" { return "wadd(" + a + ", " + b + ")" }
  if o == "-%" { return "wsub(" + a + ", " + b + ")" }
  if o == "*%" { return "wmul(" + a + ", " + b + ")" }
  if o == "&" { return "band(" + a + ", " + b + ")" }
  if o == "|" { return "bor(" + a + ", " + b + ")" }
  if o == "^" { return "bxor(" + a + ", " + b + ")" }
  if o == "<<" { return "shl(" + a + ", " + b + ", " + line + ")" }
  if o == ">>" { return "shr(" + a + ", " + b + ", " + line + ")" }
  if o == "==" { return "(" + a + " === " + b + ")" }
  if o == "!=" { return "(" + a + " !== " + b + ")" }
  return "(" + a + " " + o + " " + b + ")" // < <= > >= (a number and a BigInt compare by value)
}

fn js_compound(w: JFn, o: Str, ty: Type, cur: Str, rhs: Str, line: Str) -> Str {
  if tk(ty) == K_INT { return js_int_op(o, cur, rhs, line) }
  if tk(ty) == K_FLOAT { return "(" + cur + " " + o + " " + rhs + ")" }
  return js_fname(w.g, "__str_concat") + "(" + cur + ", " + rhs + ")"
}

fn js_expr(w: JFn, e: Expr) -> Str {
  let g = w.g
  let line = js_loc(w, e.pos)
  match e.kind {
    ExprKind.IntLit(v) {
      var suffix = "n"
      if v >= -9007199254740991 && v <= 9007199254740991 { suffix = "" }
      if v < 0 { return "(" + Str(v) + suffix + ")" }
      return Str(v) + suffix
    }
    ExprKind.FloatLit(text) { return js_float(text) }
    ExprKind.BoolLit(b) {
      if b { return "true" }
      return "false"
    }
    ExprKind.StrLit(s) { return js_str_const(g, s) }
    ExprKind.NoneLit { return "null" }
    ExprKind.SomeOf(inner) { return js_expr(w, inner) }
    ExprKind.Ident(_) {
      if e.sym == SYM_LOCAL { return js_local(w, e.num) }
      if e.sym == SYM_FN { return js_fname(g, e.ref) }
      return js_expr(w, unwrap(unwrap(map_get(g.ck.consts, e.ref)).value))
    }
    ExprKind.Lambda(_) {
      // Captured values are copied when the function value is created (capture by value).
      let lam = unwrap(e.lam)
      let n = g.lambda_count
      g.lambda_count += 1
      let make = js_fn(g, lam, "q" + Str(n) + "_")
      let caps: [Str] = []
      for cap in lam.captures { push(caps, js_local(w, cap.outer)) }
      return "(" + make + ")(" + join(caps, ", ") + ")"
    }
    ExprKind.Field(base, _) {
      if e.ck == CK_VARIANT {
        if unwrap(map_get(g.ck.enums, e.ref)).plain { return Str(e.num) }
        return "V_" + js_ident(g, e.ref) + "_" + Str(e.num)
      }
      return js_expr(w, base) + ".f" + Str(e.num)
    }
    ExprKind.Index(base, idx) {
      var helper = "idx"
      if tk(base.ty) == K_STR { helper = "sidx" }
      let a = js_expr(w, base)
      let b = js_expr(w, idx)
      return helper + "(" + a + ", " + b + ", " + line + ")"
    }
    ExprKind.ArrayLit(elems) {
      let parts: [Str] = []
      for el in elems { push(parts, js_expr(w, el)) }
      return "[" + join(parts, ", ") + "]"
    }
    ExprKind.Repeat(value, count) {
      let a = js_expr(w, value)
      let b = js_expr(w, count)
      return "rep(" + a + ", " + b + ", " + line + ")"
    }
    ExprKind.Unary(op, inner) {
      if op == "!" { return "(!" + js_expr(w, inner) + ")" }
      if tk(e.ty) == K_FLOAT { return "(-" + js_expr(w, inner) + ")" }
      return "neg(" + js_expr(w, inner) + ", " + line + ")"
    }
    ExprKind.Binary(o, l, r) {
      if o == "&&" || o == "||" {
        let a = js_expr(w, l)
        let b = js_expr(w, r)
        return "(" + a + " " + o + " " + b + ")"
      }
      if o == "?:" {
        match r.kind {
          ExprKind.Binary(_, x, y) {
            let cv = js_expr(w, l)
            let xv = js_expr(w, x)
            let yv = js_expr(w, y)
            return "(" + cv + " ? " + xv + " : " + yv + ")"
          }
          _ { }
        }
      }
      if o == "??" {
        let t = js_tmp(w)
        let a = js_expr(w, l)
        let b = js_expr(w, r)
        return "((" + t + " = " + a + ") !== null ? " + t + " : " + b + ")"
      }
      let a = js_expr(w, l)
      let b = js_expr(w, r)
      let k = tk(e.oty)
      if k == K_OPT {
        // T? == T?, T? == T, T? == none: a missing value is null
        let it = inner_of(e.oty)
        let ta = js_tmp(w)
        let tb = js_tmp(w)
        var eq = "(" + ta + " === " + tb + ")"
        if tk(it) == K_INT { eq = js_int_op("==", ta, tb, line) }
        if tk(it) == K_STR { eq = js_fname(g, "__str_eq") + "(" + ta + ", " + tb + ")" }
        var bang = ""
        if o == "!=" { bang = "!" }
        return bang + "(" + ta + " = " + a + ", " + tb + " = " + b + ", " + ta + " === null || " + tb + " === null ? " + ta + " === " + tb + " : " + eq + ")"
      }
      if k == K_INT { return js_int_op(o, a, b, line) }
      if k == K_STR {
        if o == "+" { return js_fname(g, "__str_concat") + "(" + a + ", " + b + ")" }
        if o != "==" && o != "!=" { return "(" + js_fname(g, "__str_cmp") + "(" + a + ", " + b + ") " + o + " 0)" }
        var bang = ""
        if o == "!=" { bang = "!" }
        return bang + js_fname(g, "__str_eq") + "(" + a + ", " + b + ")"
      }
      var jo = o
      if o == "==" { jo = "===" }
      if o == "!=" { jo = "!==" }
      return "(" + a + " " + jo + " " + b + ")"
    }
    ExprKind.Try(inner) {
      w.uses_try = true
      return "tryv(" + js_expr(w, inner) + ")"
    }
    ExprKind.Call(callee, call_args) { return js_call(w, e, callee, call_args, line) }
  }
}

fn js_num(a: [Str], i: Int) -> Str { return "Number(" + a[i] + ")" }

fn js_call(w: JFn, e: Expr, callee: Expr, call_args: [Arg], line: Str) -> Str {
  let g = w.g
  let a: [Str] = []
  for x in call_args { push(a, js_expr(w, x.value)) }
  if e.ck == CK_FN {
    if !w.f.prelude {
      match map_get(g.ck.fns, e.ref) {
        some(callee_fn) {
          // remember where the program called a standard function (see trap)
          if callee_fn.prelude { return "(ul = " + line + ", " + js_fname(g, e.ref) + "(" + join(a, ", ") + "))" }
        }
        none { }
      }
    }
    return js_fname(g, e.ref) + "(" + join(a, ", ") + ")"
  }
  if e.ck == CK_CLOSURE { return "(" + js_expr(w, callee) + ")(" + join(a, ", ") + ")" }
  if e.ck == CK_STRUCT {
    let parts: [Str] = []
    for i in 0..len(a) { push(parts, "f" + Str(i) + ": " + a[i]) }
    return "{ " + join(parts, ", ") + " }"
  }
  if e.ck == CK_VARIANT {
    var s = "{ t: " + Str(e.num)
    for i in 0..len(a) { s = s + ", p" + Str(i) + ": " + a[i] }
    return s + " }"
  }
  let name = e.ref
  if e.ck == CK_CONV {
    if name == "i2f" { return "Number(" + a[0] + ")" }
    if name == "f2i" { return "f2i(" + a[0] + ", " + line + ")" }
    if name == "i2s" { return js_fname(g, "__int_to_str") + "(" + a[0] + ")" }
    if name == "f2s" { return js_fname(g, "__float_to_str") + "(" + a[0] + ")" }
    return js_fname(g, "__bool_to_str") + "(" + a[0] + ")"
  }
  if e.ck == CK_BUILTIN {
    if name == "len" { return a[0] + ".length" }
    if name == "push" { return a[0] + ".push(" + a[1] + ")" }
    if name == "pop" { return "pop(" + a[0] + ", " + line + ")" }
    if name == "unwrap" {
      if tk(call_args[0].value.ty) != K_RES { return "unwrapOpt(" + a[0] + ", " + line + ")" }
      let t = js_tmp(w)
      return "((" + t + " = " + a[0] + ").e !== null ? (" + js_fname(g, "__panic_store") + "(" + t + ".e), trap(6, " + line + ")) : " + t + ".v)"
    }
    if name == "panic" { return "(" + js_fname(g, "__panic_store") + "(" + a[0] + "), trap(6, " + line + "))" }
    if name == "exit" { return "wasi.proc_exit(Number(BigInt.asIntN(32, BigInt(" + a[0] + "))))" }
    if name == "assert" { return "(" + a[0] + " || (" + js_fname(g, "__panic_store") + "(" + a[1] + "), trap(6, " + line + ")))" }
    if name == "ok" { return "{ e: null, v: " + a[0] + " }" }
    if name == "err" { return "{ e: " + a[0] + ", v: undefined }" }
    if name == "sqrt" { return "Math.sqrt(" + a[0] + ")" }
    if name == "floor" { return "Math.floor(" + a[0] + ")" }
    return "Math.ceil(" + a[0] + ")"
  }
  // intrinsics (prelude only)
  if name == "__str_new" { return "strNew(" + a[0] + ", " + line + ")" }
  if name == "__str_set" { return "(" + a[0] + "[" + js_num(a, 1) + "] = " + js_num(a, 2) + ")" }
  if name == "__str_copy" { return a[0] + ".set(" + a[2] + ".subarray(" + js_num(a, 3) + ", " + js_num(a, 3) + " + " + js_num(a, 4) + "), " + js_num(a, 1) + ")" }
  if name == "__mem8" { return "(mem[" + js_num(a, 0) + "] = " + js_num(a, 1) + ")" }
  if name == "__mem32" { return "dv.setUint32(" + js_num(a, 0) + ", Number(BigInt.asUintN(32, BigInt(" + a[1] + "))), true)" }
  if name == "__load8" { return "mem[" + js_num(a, 0) + "]" }
  if name == "__load32" { return "dv.getUint32(" + js_num(a, 0) + ", true)" }
  if name == "__load64" { return "nrm(dv.getBigInt64(" + js_num(a, 0) + ", true))" }
  if name == "__f64_bits" { return "bits(" + a[0] + ")" }
  if name == "__f64_from_bits" { return "fromBits(" + a[0] + ")" }
  if name == "__fd_write" || name == "__ffd_write" || name == "__fd_read" || name == "__ffd_read" {
    var host = "fd_read"
    if ends_with(name, "write") { host = "fd_write" }
    return "wasi." + host + "(" + js_num(a, 0) + ", " + js_num(a, 1) + ", " + js_num(a, 2) + ", " + js_num(a, 3) + ")"
  }
  if name == "__clock" { return "wasi.clock_time_get(1, 1n, " + js_num(a, 0) + ")" }
  if name == "__wall" { return "wasi.clock_time_get(0, 1n, " + js_num(a, 0) + ")" }
  if name == "__sleep" || name == "__append_ok" || name == "__dir_entry" || name == "__mem_stat" || name == "__file_remove" || name == "__file_op" { return "(-8)" }
  if name == "__path_open" {
    let t = js_tmp(w)
    return "(" + t + " = BigInt(" + a[3] + "), wasi.path_open(3, 0, " + js_num(a, 0) + ", " + js_num(a, 1) + ", " + js_num(a, 2) + ", " + t + ", " + t + ", 0, 12))"
  }
  if name == "__fd_close" { return "wasi.fd_close(" + js_num(a, 0) + ")" }
  if name == "__env_get" { return "(-1)" }
  if starts_with(name, "__proc_") || starts_with(name, "__pfd_") || starts_with(name, "__dev_") || starts_with(name, "__ffi_") { return "(-8)" }
  if name == "__args_sizes" { return "wasi.args_sizes_get(" + js_num(a, 0) + ", " + js_num(a, 1) + ")" }
  if name == "__args_get" { return "wasi.args_get(" + js_num(a, 0) + ", " + js_num(a, 1) + ")" }
  if name == "__random" { return "wasi.random_get(" + js_num(a, 0) + ", " + js_num(a, 1) + ")" }
  panic("jsgen: unknown call " + name)
}

fn js_emit(w: JFn, s: Str) { push(w.out, w.ind + s) }

fn js_block(w: JFn, stmts: [Stmt]) {
  let saved = w.ind
  w.ind = w.ind + "  "
  for s in stmts { js_stmt(w, s) }
  w.ind = saved
}

fn js_stmt(w: JFn, s: Stmt) {
  let g = w.g
  let line = js_loc(w, s.pos)
  match s.kind {
    StmtKind.Let(_, name, _, init) {
      if name == "_" || tk(init.ty) == K_NEVER {
        js_emit(w, js_expr(w, init) + ";")
      } else {
        js_emit(w, js_local(w, s.local) + " = " + js_expr(w, init) + ";")
      }
    }
    StmtKind.Assign(op, target, value) {
      let o = substr(op, 0, len(op) - 1)
      match target.kind {
        ExprKind.Ident(_) {
          let v = js_local(w, target.num)
          if op == "=" {
            js_emit(w, v + " = " + js_expr(w, value) + ";")
          } else {
            let rhs = js_expr(w, value)
            js_emit(w, v + " = " + js_compound(w, o, s.oty, v, rhs, line) + ";")
          }
        }
        ExprKind.Field(base, _) {
          let fld = ".f" + Str(target.num)
          if op == "=" {
            let b = js_expr(w, base)
            js_emit(w, b + fld + " = " + js_expr(w, value) + ";")
          } else {
            let ts = js_tmp(w)
            let b = js_expr(w, base)
            let rhs = js_expr(w, value)
            js_emit(w, ts + " = " + b + "; " + ts + fld + " = " + js_compound(w, o, s.oty, ts + fld, rhs, line) + ";")
          }
        }
        ExprKind.Index(base, idx) {
          if op == "=" {
            let b = js_expr(w, base)
            let i = js_expr(w, idx)
            let v = js_expr(w, value)
            js_emit(w, "setIdx(" + b + ", " + i + ", " + v + ", " + line + ");")
          } else {
            let ta = js_tmp(w)
            let ti = js_tmp(w)
            let b = js_expr(w, base)
            let i = js_expr(w, idx)
            let rhs = js_expr(w, value)
            js_emit(w, ta + " = " + b + "; " + ti + " = " + i + "; setIdx(" + ta + ", " + ti + ", "
              + js_compound(w, o, s.oty, "idx(" + ta + ", " + ti + ", " + line + ")", rhs, line) + ", " + line + ");")
          }
        }
        _ { panic("jsgen: invalid assignment target") }
      }
    }
    StmtKind.If(cond, then, els) {
      js_emit(w, "if (" + js_expr(w, cond) + ") {")
      js_block(w, then)
      match els {
        some(b) {
          js_emit(w, "} else {")
          js_block(w, b)
        }
        none { }
      }
      js_emit(w, "}")
    }
    StmtKind.While(cond, body) {
      js_emit(w, "while (" + js_expr(w, cond) + ") {")
      js_block(w, body)
      js_emit(w, "}")
    }
    StmtKind.For(_, from, to, body) {
      let i = js_local(w, s.local)
      let end = js_tmp(w)
      let a = js_expr(w, from)
      let b = js_expr(w, to)
      js_emit(w, i + " = " + a + "; " + end + " = " + b + ";")
      js_emit(w, "for (; " + i + " < " + end + "; " + i + " = inc(" + i + ")) {")
      js_block(w, body)
      js_emit(w, "}")
    }
    StmtKind.ForIn(_, iter, body) {
      let ta = js_tmp(w)
      let ti = js_tmp(w)
      js_emit(w, ta + " = " + js_expr(w, iter) + ";")
      js_emit(w, "for (" + ti + " = 0; " + ti + " < " + ta + ".length; " + ti + "++) {")
      push(w.out, w.ind + "  " + js_local(w, s.local) + " = " + ta + "[" + ti + "];")
      js_block(w, body)
      js_emit(w, "}")
    }
    StmtKind.Return(value) {
      match value {
        some(v) { js_emit(w, "return " + js_expr(w, v) + ";") }
        none { js_emit(w, "return;") }
      }
    }
    StmtKind.Break { js_emit(w, "break;") }
    StmtKind.Continue { js_emit(w, "continue;") }
    StmtKind.ExprStmt(e) { js_emit(w, js_expr(w, e) + ";") }
    StmtKind.Match(subject, arms) {
      let m = js_tmp(w)
      js_emit(w, m + " = " + js_expr(w, subject) + ";")
      // Many arms: a flat row of `if (!done && cond)` instead of a chain of `else if`,
      // which JavaScript engines parse recursively (2,000 arms overflow their stack).
      var flat = ""
      if len(arms) > 64 {
        flat = js_tmp(w)
        js_emit(w, flat + " = false;")
      }
      var first = true
      for a in arms {
        var cond = ""
        let binds: [Str] = []
        var bound = -1
        if len(a.locals) > 0 { bound = a.locals[0] }
        match a.pat {
          Pattern.Wild(_) { }
          Pattern.NoneP(_) { cond = m + " === null" }
          Pattern.SomeP(_, _) {
            cond = m + " !== null"
            if bound >= 0 { push(binds, js_local(w, bound) + " = " + m + ";") }
          }
          Pattern.OkP(_, _) {
            cond = m + ".e === null"
            if bound >= 0 { push(binds, js_local(w, bound) + " = " + m + ".v;") }
          }
          Pattern.ErrP(_, _) {
            cond = m + ".e !== null"
            if bound >= 0 { push(binds, js_local(w, bound) + " = " + m + ".e;") }
          }
          Pattern.Variant(_, _, _, _) {
            if unwrap(map_get(g.ck.enums, s.ename)).plain {
              cond = m + " === " + Str(a.tag)
            } else {
              cond = m + ".t === " + Str(a.tag)
            }
            for i in 0..len(a.locals) {
              if a.locals[i] >= 0 { push(binds, js_local(w, a.locals[i]) + " = " + m + ".p" + Str(i) + ";") }
            }
          }
        }
        if len(flat) > 0 {
          if len(cond) == 0 {
            js_emit(w, "if (!" + flat + ") {")
          } else {
            js_emit(w, "if (!" + flat + " && (" + cond + ")) {")
          }
          push(w.out, w.ind + "  " + flat + " = true;")
          for b in binds { push(w.out, w.ind + "  " + b) }
          js_block(w, a.body)
          js_emit(w, "}")
          continue
        }
        if len(cond) == 0 {
          if first { js_emit(w, "{") } else { js_emit(w, "} else {") }
        } else if first {
          js_emit(w, "if (" + cond + ") {")
        } else {
          js_emit(w, "} else if (" + cond + ") {")
        }
        first = false
        for b in binds { push(w.out, w.ind + "  " + b) }
        js_block(w, a.body)
      }
      if len(flat) == 0 { js_emit(w, "}") }
    }
  }
}

// Text of a top-level function, or (for an anonymous function) of the factory
// `(captures) => (params) => {...}`.
fn js_fn(g: JGen, f: FnInfo, prefix: Str) -> Str {
  let tmps: [Str] = []
  let out: [Str] = []
  let w = JFn(g: g, f: f, prefix: prefix, tmps: tmps, out: out, ind: "    ", uses_try: false)
  js_block(w, f.decl.body)
  let n_params = len(f.params)
  let decls: [Str] = []
  for id in n_params..len(f.locals) {
    var captured = false
    for cap in f.captures {
      if cap.inner == id { captured = true }
    }
    if !captured { push(decls, js_local(w, id)) }
  }
  for t in tmps { push(decls, t) }
  let params: [Str] = []
  for i in 0..n_params { push(params, js_local(w, i)) }
  let lines: [Str] = []
  if f.is_lambda {
    push(lines, "(" + join(params, ", ") + ") => {")
  } else {
    push(lines, "  function " + js_fname(g, f.name) + "(" + join(params, ", ") + ") {")
  }
  if len(decls) > 0 { push(lines, "    let " + join(decls, ", ") + ";") }
  if w.uses_try {
    push(lines, "    try {")
    for l in out { push(lines, "  " + l) }
    push(lines, "    } catch (e) { if (e instanceof TryErr) return { e: e.e, v: undefined }; throw e; }")
  } else {
    for l in out { push(lines, l) }
  }
  push(lines, "  }")
  if !f.is_lambda { return join(lines, "\n") }
  let caps: [Str] = []
  for cap in f.captures { push(caps, js_local(w, cap.inner)) }
  return "(" + join(caps, ", ") + ") => " + join(lines, "\n")
}

fn js_str_list(xs: [Str]) -> Str {
  let parts: [Str] = []
  for x in xs { push(parts, json_str(x)) }
  return "[" + join(parts, ",") + "]"
}

// Generates an ES module whose default export is a factory `instantiate(wasi)`.
// `files` are the user source files (index 0 is the root file).
fn generate_js(ck: Checker, files: [Str]) -> Str {
  let str_consts: [Str] = []
  let g = JGen(ck: ck, str_consts: str_consts, str_keys: map_new(), idents: map_new(), lambda_count: 0)

  let reach: Map<Bool> = map_new()
  let work: [FnInfo] = []
  for f in ck.fn_order {
    if !f.prelude && (f.name == "main" || f.is_pub) {
      map_set(reach, f.name, true)
      push(work, f)
    }
  }
  while len(work) > 0 {
    let f = pop(work)
    for callee in f.calls {
      if !map_has(reach, callee) {
        map_set(reach, callee, true)
        push(work, unwrap(map_get(ck.fns, callee)))
      }
    }
  }
  let live: [FnInfo] = []
  let intr: [Str] = []
  for f in ck.fn_order {
    if map_has(reach, f.name) {
      push(live, f)
      for i in f.intr { add_unique(intr, i) }
    }
  }
  let imports: [Str] = []
  if contains(intr, "__fd_write") || contains(intr, "__ffd_write") { push(imports, "fd_write") }
  if contains(intr, "__fd_read") || contains(intr, "__ffd_read") { push(imports, "fd_read") }
  if contains(intr, "__clock") || contains(intr, "__wall") { push(imports, "clock_time_get") }
  if contains(intr, "__path_open") { push(imports, "path_open") }
  if contains(intr, "__fd_close") { push(imports, "fd_close") }
  if contains(intr, "__args_sizes") { push(imports, "args_sizes_get") }
  if contains(intr, "__args_get") { push(imports, "args_get") }
  if contains(intr, "__random") { push(imports, "random_get") }
  if contains(intr, "__exit") { push(imports, "proc_exit") }
  let caps: [Str] = []
  if contains(intr, "__fd_write") || contains(intr, "__fd_read") { push(caps, "io") }
  if contains(intr, "__path_open") { push(caps, "fs") }
  if contains(intr, "__clock") || contains(intr, "__wall") { push(caps, "time") }
  if contains(intr, "__args_sizes") || contains(intr, "__exit") { push(caps, "env") }
  if contains(intr, "__random") { push(caps, "rand") }

  let bodies: [Str] = []
  for f in live { push(bodies, js_fn(g, f, "")) }
  // shared objects for payload-free variants of enums that also have payload variants
  let singles: [Str] = []
  for ename in map_keys(ck.enums) {
    let en = unwrap(map_get(ck.enums, ename))
    if en.plain { continue }
    for tag in 0..len(en.variants) {
      if len(en.variants[tag].fields) == 0 {
        push(singles, "const V_" + js_ident(g, en.name) + "_" + Str(tag) + " = { t: " + Str(tag) + " };")
      }
    }
  }
  let exp = ["memory: { buffer }", "__trap_kind: tk", "__trap_line: tl"]
  for f in live {
    if f.prelude { continue }
    if f.name == "main" {
      push(exp, "_start: " + js_fname(g, "main"))
    } else if f.is_pub {
      // callers pass and receive BigInt for Int, as before
      let ps: [Str] = []
      let conv: [Str] = []
      for k in 0..len(f.params) {
        push(ps, "a" + Str(k))
        push(conv, js_in(f.params[k].ty, "a" + Str(k)))
      }
      let call = js_out(f.ret, js_fname(g, f.name) + "(" + join(conv, ", ") + ")")
      push(exp, json_str(f.name) + ": (" + join(ps, ", ") + ") => " + call)
    }
  }
  let body = js_runtime() + join(g.str_consts, "\n") + "\n" + join(singles, "\n") + "\n" + join(bodies, "\n")
    + "\n  return { " + join(exp, ", ") + " };"
  let meta = "instantiate.imports = " + js_str_list(imports) + ";\ninstantiate.capabilities = " + js_str_list(caps)
    + ";\ninstantiate.files = " + js_str_list(files) + ";\n"
  return "// Generated by the Ink compiler (JavaScript back end). Do not edit.\n"
    + "// Usage: import program from './this-file.mjs'; import { instantiate } from 'ink/src/host.js'; instantiate(program, {...}).run()\n"
    + "'use strict';\nexport default function instantiate(wasi) {\n" + body + "\n}\n" + meta
}
