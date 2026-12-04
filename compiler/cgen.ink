// C code generator (native back end).
//
// Produces one self-contained C99 file (runtime included). Every Ink
// expression is flattened into simple C statements whose operands are "atoms"
// (locals, temporaries, literals). This fixes Ink's left-to-right evaluation
// order (C leaves argument order unspecified) and makes garbage collection
// precise: every reference value is stored in a slot of the function's root
// array `r[]` the moment it is produced.
import "check_body.ink"
import "runtime_text.ink"

struct CGen {
  var uses_net: Bool            // the program calls a network intrinsic: compile the socket code in
  var uses_proc: Bool           // the program runs other programs: compile the process code in
  var uses_dev: Bool            // the program opens devices: compile the device code in
  var uses_ffi: Bool            // the program calls foreign functions: compile the loader in
  var uses_thread: Bool         // the program starts threads: thread-local heaps and the thread code
  ck: Checker
  files: [Str]                  // user source files; index 0 is the root file
  idents: Map<Str>              // Ink name -> C identifier suffix
  statics: [Str]
  maps: Map<Str>                // reference map -> static name
  strs: Map<Str>                // string literal -> static name
  singles: Map<Str>             // payload-free variant -> static name
  fn_refs: Map<Str>             // function used as a value -> static closure name
  protos: [Str]
  bodies: [Str]
  inits: [Str]
  var lambda_count: Int
}

// State for one function being generated.
struct FnGen {
  g: CGen
  f: FnInfo
  decls: [Str]                  // declarations of value locals and temporaries
  lname: [Str]                  // C expression for each Ink local
  out: [Str]
  var ind: Str
  var n_roots: Int
  var root_top: Int
  var n_tmp: Int
  var fast: Bool                // generating the unchecked version of a loop (see loop versioning)
  fast_place: [Str]             // C lvalue (without the slot name) of each proven element access
  var n_fast: Int
}

// ---- names and types --------------------------------------------------------

fn c_ident(g: CGen, name: Str) -> Str {
  match map_get(g.idents, name) {
    some(id) { return id }
    none { }
  }
  let b = bytes(name)
  for i in 0..len(b) {
    if !is_id_char(b[i]) { b[i] = '_' }
  }
  let id = from_bytes(b) + "_" + Str(map_len(g.idents))
  map_set(g.idents, name, id)
  return id
}

fn c_fname(g: CGen, name: Str) -> Str { return "f_" + c_ident(g, name) }

fn is_plain_enum(g: CGen, t: Type) -> Bool {
  match t {
    Type.Enum(n) { return unwrap(map_get(g.ck.enums, n)).plain }
    _ { return false }
  }
}

// Reference types are garbage-collected objects; the rest are C scalars.
fn is_ref(g: CGen, t: Type) -> Bool {
  let k = tk(t)
  if k == K_INT || k == K_FLOAT || k == K_BOOL { return false }
  return !is_plain_enum(g, t)
}

fn c_type(g: CGen, t: Type) -> Str {
  let k = tk(t)
  if k == K_INT { return "int64_t" }
  if k == K_FLOAT { return "double" }
  if is_ref(g, t) { return "Obj*" }
  return "int32_t"
}

fn ret_type(g: CGen, t: Type) -> Str {
  if tk(t) == K_UNIT { return "void" }
  return c_type(g, t)
}

fn to_val(g: CGen, t: Type, a: Str) -> Str {
  if tk(t) == K_FLOAT { return "VF(" + a + ")" }
  if is_ref(g, t) { return "VP(" + a + ")" }
  return "VI(" + a + ")"
}

fn from_slot(g: CGen, t: Type, x: Str) -> Str {
  let k = tk(t)
  if k == K_FLOAT { return x + ".f" }
  if is_ref(g, t) { return x + ".p" }
  if k == K_INT { return x + ".i" }
  return "(int32_t)" + x + ".i"
}

fn slot_of(g: CGen, t: Type) -> Str {
  if tk(t) == K_FLOAT { return "f" }
  if is_ref(g, t) { return "p" }
  return "i"
}

// Array element kind for the runtime: 0 values, 1 references, 2 bytes (Bool arrays).
fn elem_kind(g: CGen, elem: Type) -> Str {
  if is_ref(g, elem) { return "1" }
  if tk(elem) == K_BOOL { return "2" }
  return "0"
}

fn elem_read(g: CGen, elem: Type, a: Str, i: Str) -> Str {
  if tk(elem) == K_BOOL { return "(int32_t)BYTES(" + a + "->s[0].p)[" + i + "]" }
  return from_slot(g, elem, a + "->s[0].p->s[" + i + "]")
}

fn elem_place(g: CGen, elem: Type, a: Str, i: Str) -> Str {
  if tk(elem) == K_BOOL { return "BYTES(" + a + "->s[0].p)[" + i + "]" }
  return a + "->s[0].p->s[" + i + "]." + slot_of(g, elem)
}

// ---- static data ------------------------------------------------------------

fn static_header() -> Str { return "static struct { Obj* next; const uint8_t* map; uint32_t n; uint8_t kind, mark; uint16_t pad; " }

// Name of the static map saying which slots of an object hold references ("NULL" if none do).
fn map_for(g: CGen, types: [Type]) -> Str {
  var any = false
  let bits: [Str] = []
  for t in types {
    if is_ref(g, t) {
      any = true
      push(bits, "1")
    } else {
      push(bits, "0")
    }
  }
  if !any { return "NULL" }
  let key = join(bits, ",")
  match map_get(g.maps, key) {
    some(name) { return name }
    none { }
  }
  let name = "M" + Str(map_len(g.maps))
  map_set(g.maps, key, name)
  push(g.statics, "static const uint8_t " + name + "[] = { " + key + " };")
  return name
}

fn str_const(g: CGen, s: Str) -> Str {
  match map_get(g.strs, s) {
    some(name) { return "((Obj*)&" + name + ")" }
    none { }
  }
  let name = "S" + Str(map_len(g.strs))
  map_set(g.strs, s, name)
  let nums: [Str] = []
  for i in 0..len(s) { push(nums, Str(s[i])) }
  var data = "0"
  if len(s) > 0 { data = join(nums, ",") }
  push(g.statics, static_header() + "uint8_t b[" + Str(max(1, len(s))) + "]; } " + name + " = { 0, 0, " + Str(len(s)) + ", 2, 1, 0, { " + data + " } };")
  return "((Obj*)&" + name + ")"
}

// Payload-free variant of an enum that has payloads elsewhere: one shared static object.
fn variant_const(g: CGen, ename: Str, tag: Int) -> Str {
  let key = ename + ":" + Str(tag)
  match map_get(g.singles, key) {
    some(name) { return "((Obj*)&" + name + ")" }
    none { }
  }
  let name = "V" + Str(map_len(g.singles))
  map_set(g.singles, key, name)
  push(g.statics, static_header() + "Val s[1]; } " + name + " = { 0, 0, 1, 0, 1, 0, { { " + Str(tag) + " } } };")
  return "((Obj*)&" + name + ")"
}

// C type of a pointer to a function with these parameter and return types.
fn sig_of(g: CGen, params: [Type], ret: Type, closure: Bool) -> Str {
  let parts: [Str] = []
  if closure { push(parts, "Obj*") }
  for p in params { push(parts, c_type(g, p)) }
  var list = join(parts, ", ")
  if len(parts) == 0 { list = "void" }
  return ret_type(g, ret) + " (*)(" + list + ")"
}

// A named function used as a value: a static closure and a forwarding wrapper.
fn fn_ref(g: CGen, name: Str) -> Str {
  match map_get(g.fn_refs, name) {
    some(sname) { return "((Obj*)&" + sname + ")" }
    none { }
  }
  let f = unwrap(map_get(g.ck.fns, name))
  let w = "w_" + c_ident(g, name)
  let params = ["Obj* self"]
  let call_args: [Str] = []
  for i in 0..len(f.params) {
    push(params, c_type(g, f.params[i].ty) + " a" + Str(i))
    push(call_args, "a" + Str(i))
  }
  var ret_kw = "return "
  if tk(f.ret) == K_UNIT { ret_kw = "" }
  push(g.bodies, "static " + ret_type(g, f.ret) + " " + w + "(" + join(params, ", ") + ") { (void)self; " + ret_kw + c_fname(g, name) + "(" + join(call_args, ", ") + "); }")
  let sname = "FR" + Str(map_len(g.fn_refs))
  map_set(g.fn_refs, name, sname)
  push(g.statics, static_header() + "Val s[1]; } " + sname + ";")
  push(g.inits, sname + ".n = 1; " + sname + ".mark = 1; " + sname + ".s[0].i = (int64_t)(intptr_t)&" + w + ";")
  return "((Obj*)&" + sname + ")"
}

// ---- per-function helpers -----------------------------------------------------

fn emit(fg: FnGen, s: Str) { push(fg.out, fg.ind + s) }
fn indent(fg: FnGen) { fg.ind = fg.ind + "  " }
fn dedent(fg: FnGen) { fg.ind = substr(fg.ind, 0, len(fg.ind) - 2) }

fn new_root(fg: FnGen) -> Str {
  let k = fg.root_top
  fg.root_top += 1
  if fg.root_top > fg.n_roots { fg.n_roots = fg.root_top }
  return "r[" + Str(k) + "]"
}

// A fresh temporary of type t: a root slot for references, a C local otherwise.
fn tmp(fg: FnGen, t: Type) -> Str {
  if is_ref(fg.g, t) { return new_root(fg) }
  let name = "t" + Str(fg.n_tmp)
  fg.n_tmp += 1
  push(fg.decls, c_type(fg.g, t) + " " + name + " = 0;")
  return name
}

// Trap location: line in the low 20 bits, source file index above. Prelude internals report 0.
fn loc(fg: FnGen, pos: Pos) -> Str {
  if fg.f.prelude { return "0" }
  return Str(min(pos.line, 1048575) + max(pos.file - 1, 0) * 1048576)
}

fn emit_return(fg: FnGen, atom: Str) {
  if len(atom) == 0 {
    emit(fg, "{ INK_LEAVE(); return; }")
  } else {
    emit(fg, "{ INK_LEAVE(); return " + atom + "; }")
  }
}

fn int_lit(v: Int) -> Str {
  if v == -9223372036854775808 { return "INT64_MIN" }
  if v < 0 { return "(-INT64_C(" + Str(0 - v) + "))" }
  return "INT64_C(" + Str(v) + ")"
}

fn float_lit(text: Str) -> Str {
  if starts_with(text, "-") { return "(" + text + ")" }
  return text
}

// Int operation on atoms. Trapping operations are stored in a temporary so that
// traps happen in source order.
fn int_op(fg: FnGen, op: Str, a: Str, b: Str, line: Str) -> Str {
  var helper = ""
  if op == "+" { helper = "ink_add" }
  if op == "-" { helper = "ink_sub" }
  if op == "*" { helper = "ink_mul" }
  if op == "/" { helper = "ink_div" }
  if op == "%" { helper = "ink_rem" }
  if op == "<<" { helper = "ink_shl" }
  if op == ">>" { helper = "ink_shr" }
  if len(helper) > 0 {
    let t = tmp(fg, Type.Int)
    emit(fg, t + " = " + helper + "(" + a + ", " + b + ", " + line + ");")
    return t
  }
  if op == "+%" { return "((int64_t)((uint64_t)" + a + " + (uint64_t)" + b + "))" }
  if op == "-%" { return "((int64_t)((uint64_t)" + a + " - (uint64_t)" + b + "))" }
  if op == "*%" { return "((int64_t)((uint64_t)" + a + " * (uint64_t)" + b + "))" }
  return "(" + a + " " + op + " " + b + ")"
}

// `cur op rhs` for a compound assignment on a value of type ty.
fn compound(fg: FnGen, op: Str, ty: Type, cur: Str, rhs: Str, line: Str) -> Str {
  let k = tk(ty)
  if k == K_INT { return int_op(fg, op, cur, rhs, line) }
  if k == K_FLOAT {
    // its own statement, so that no compiler fuses a*b+c
    let t = tmp(fg, Type.Float)
    emit(fg, t + " = " + cur + " " + op + " " + rhs + ";")
    return t
  }
  let t = new_root(fg)
  emit(fg, t + " = " + c_fname(fg.g, "__str_concat") + "(" + cur + ", " + rhs + ");")
  return t
}

fn panic_with(fg: FnGen, msg: Str, line: Str) {
  emit(fg, c_fname(fg.g, "__panic_store") + "(" + msg + ");")
  emit(fg, "ink_trap(6, " + line + ");")
}

// Emits a call; stores a non-unit result in a temporary and returns it.
// Returns "" for an expression that never returns.
fn result(fg: FnGen, ty: Type, call_text: Str) -> Str {
  let k = tk(ty)
  if k == K_UNIT {
    emit(fg, call_text + ";")
    return "0"
  }
  if k == K_NEVER {
    emit(fg, call_text + ";")
    return ""
  }
  let t = tmp(fg, ty)
  emit(fg, t + " = " + call_text + ";")
  return t
}

// ---- expressions ------------------------------------------------------------

// Evaluates e, emitting statements; returns an atom, or "" if e never returns.
fn gen_expr(fg: FnGen, e: Expr) -> Str {
  let g = fg.g
  let line = loc(fg, e.pos)
  match e.kind {
    ExprKind.IntLit(v) { return int_lit(v) }
    ExprKind.FloatLit(text) { return float_lit(text) }
    ExprKind.BoolLit(b) {
      if b { return "1" }
      return "0"
    }
    ExprKind.StrLit(s) { return str_const(g, s) }
    ExprKind.NoneLit { return "NULL" }
    ExprKind.SomeOf(inner) {
      let a = gen_expr(fg, inner)
      let it = inner_of(e.ty)
      if is_ref(g, it) { return a }
      let t = new_root(fg)
      emit(fg, t + " = ink_box(" + to_val(g, it, a) + ");")
      return t
    }
    ExprKind.Ident(_) {
      if e.sym == SYM_LOCAL { return fg.lname[e.num] }
      if e.sym == SYM_FN { return fn_ref(g, e.ref) }
      return gen_expr(fg, unwrap(unwrap(map_get(g.ck.consts, e.ref)).value))
    }
    ExprKind.Field(base, _) {
      if e.ck == CK_VARIANT {
        if unwrap(map_get(g.ck.enums, e.ref)).plain { return Str(e.num) }
        return variant_const(g, e.ref, e.num)
      }
      let o = gen_expr(fg, base)
      let t = tmp(fg, e.ty)
      emit(fg, t + " = " + from_slot(g, e.ty, o + "->s[" + Str(e.num) + "]") + ";")
      return t
    }
    ExprKind.Index(base, idx) {
      if fg.fast && e.fx >= 0 {
        let t = tmp(fg, e.ty)
        emit(fg, t + " = " + from_slot(g, e.ty, fg.fast_place[e.fx]) + ";")
        return t
      }
      let a = gen_expr(fg, base)
      let i = gen_expr(fg, idx)
      let t = tmp(fg, e.ty)
      if tk(base.ty) == K_STR {
        emit(fg, t + " = ink_sidx(" + a + ", " + i + ", " + line + ");")
      } else {
        emit(fg, "INK_BOUNDS(" + a + ", " + i + ", " + line + ");")
        emit(fg, t + " = " + elem_read(g, e.ty, a, i) + ";")
      }
      return t
    }
    ExprKind.ArrayLit(elems) {
      let elem = inner_of(e.ty)
      let atoms: [Str] = []
      for el in elems { push(atoms, gen_expr(fg, el)) }
      let t = new_root(fg)
      emit(fg, t + " = ink_list(" + Str(len(atoms)) + ", " + elem_kind(g, elem) + ");")
      for i in 0..len(atoms) { emit(fg, elem_place(g, elem, t, Str(i)) + " = " + atoms[i] + ";") }
      emit(fg, t + "->s[1].i = " + Str(len(atoms)) + ";")
      return t
    }
    ExprKind.Repeat(value, count) {
      let elem = inner_of(e.ty)
      let v = gen_expr(fg, value)
      let n = gen_expr(fg, count)
      let t = new_root(fg)
      emit(fg, t + " = ink_repeat(" + to_val(g, elem, v) + ", " + n + ", " + elem_kind(g, elem) + ", " + line + ");")
      return t
    }
    ExprKind.Unary(op, inner) {
      let a = gen_expr(fg, inner)
      if op == "!" { return "(!" + a + ")" }
      if tk(e.ty) == K_FLOAT { return "(-" + a + ")" }
      let t = tmp(fg, Type.Int)
      emit(fg, t + " = ink_neg(" + a + ", " + line + ");")
      return t
    }
    ExprKind.Binary(op, l, r) { return gen_binary(fg, e, op, l, r, line) }
    ExprKind.Try(inner) {
      let r = gen_expr(fg, inner)
      let it = inner_of(inner.ty)
      let ret_inner = inner_of(fg.f.ret)
      emit(fg, "if (" + r + "->s[0].p) {")
      indent(fg)
      if is_ref(g, it) == is_ref(g, ret_inner) {
        // same object layout: the error result can be returned as it is
        emit_return(fg, r)
      } else {
        let nr = new_root(fg)
        emit(fg, nr + " = ink_obj(2, " + map_for(g, [Type.Str, ret_inner]) + ");")
        emit(fg, nr + "->s[0].p = " + r + "->s[0].p;")
        emit_return(fg, nr)
      }
      dedent(fg)
      emit(fg, "}")
      let t = tmp(fg, it)
      emit(fg, t + " = " + from_slot(g, it, r + "->s[1]") + ";")
      return t
    }
    ExprKind.Lambda(_) {
      let lam = unwrap(e.lam)
      let cn = "lam_" + Str(g.lambda_count)
      g.lambda_count += 1
      gen_fn(g, lam, cn)
      let slot_types = [Type.Int]
      for cap in lam.captures { push(slot_types, lam.locals[cap.inner]) }
      let t = new_root(fg)
      emit(fg, t + " = ink_obj(" + Str(len(lam.captures) + 1) + ", " + map_for(g, slot_types) + ");")
      emit(fg, t + "->s[0].i = (int64_t)(intptr_t)&" + cn + ";")
      for k in 0..len(lam.captures) {
        let cap = lam.captures[k]
        emit(fg, t + "->s[" + Str(k + 1) + "] = " + to_val(g, lam.locals[cap.inner], fg.lname[cap.outer]) + ";")
      }
      return t
    }
    ExprKind.Call(callee, call_args) { return gen_call(fg, e, callee, call_args, line) }
  }
}

// Equality of two present values of an optional's inner type.
fn opt_eq(g: CGen, it: Type, a: Str, b: Str) -> Str {
  if tk(it) == K_STR { return c_fname(g, "__str_eq") + "(" + a + ", " + b + ")" }
  return "(" + a + " == " + b + ")"
}

fn gen_binary(fg: FnGen, e: Expr, op: Str, l: Expr, r: Expr, line: Str) -> Str {
  let g = fg.g
  if op == "&&" || op == "||" {
    let t = tmp(fg, Type.Bool)
    emit(fg, t + " = " + gen_expr(fg, l) + ";")
    if op == "&&" { emit(fg, "if (" + t + ") {") } else { emit(fg, "if (!" + t + ") {") }
    indent(fg)
    let rv = gen_expr(fg, r)
    if len(rv) > 0 { emit(fg, t + " = " + rv + ";") }
    dedent(fg)
    emit(fg, "}")
    return t
  }
  if op == "?:" {
    match r.kind {
      ExprKind.Binary(_, a, b) {
        let cv = gen_expr(fg, l)
        let t = tmp(fg, e.ty)
        emit(fg, "if (" + cv + ") {")
        indent(fg)
        let av = gen_expr(fg, a)
        if len(av) > 0 { emit(fg, t + " = " + av + ";") }
        dedent(fg)
        emit(fg, "} else {")
        indent(fg)
        let bv = gen_expr(fg, b)
        if len(bv) > 0 { emit(fg, t + " = " + bv + ";") }
        dedent(fg)
        emit(fg, "}")
        return t
      }
      _ { }
    }
  }
  if op == "??" {
    let it = inner_of(l.ty)
    let lv = gen_expr(fg, l)
    if lv == "NULL" { return gen_expr(fg, r) } // `none ?? x` is just x
    let t = tmp(fg, e.ty)
    emit(fg, "if (" + lv + " != NULL) {")
    if is_ref(g, it) {
      emit(fg, "  " + t + " = " + lv + ";")
    } else {
      emit(fg, "  " + t + " = " + from_slot(g, it, lv + "->s[0]") + ";")
    }
    emit(fg, "} else {")
    indent(fg)
    let rv = gen_expr(fg, r)
    if len(rv) > 0 { emit(fg, t + " = " + rv + ";") }
    dedent(fg)
    emit(fg, "}")
    return t
  }
  let a = gen_expr(fg, l)
  let b = gen_expr(fg, r)
  let k = tk(e.oty)
  if k == K_OPT {
    // T? == T?, T? == T, T? == none
    let it = inner_of(e.oty)
    let t = tmp(fg, Type.Bool)
    var ua = a
    if !is_ref(g, it) { ua = from_slot(g, it, a + "->s[0]") }
    if b == "NULL" || a == "NULL" {
      emit(fg, t + " = (" + a + " == NULL && " + b + " == NULL);")
    } else if tk(r.ty) == K_OPT {
      var ub = b
      if !is_ref(g, it) { ub = from_slot(g, it, b + "->s[0]") }
      emit(fg, "if (" + a + " == NULL || " + b + " == NULL) { " + t + " = (" + a + " == NULL && " + b + " == NULL); } else { " + t + " = " + opt_eq(g, it, ua, ub) + "; }")
    } else {
      emit(fg, t + " = 0;")
      emit(fg, "if (" + a + " != NULL) { " + t + " = " + opt_eq(g, it, ua, b) + "; }")
    }
    if op == "!=" { return "(!" + t + ")" }
    return t
  }
  if k == K_INT { return int_op(fg, op, a, b, line) }
  if k == K_FLOAT {
    // Arithmetic gets its own statement so that no compiler fuses a*b+c
    // (results must be the same on every back end).
    if op == "+" || op == "-" || op == "*" || op == "/" {
      let t = tmp(fg, e.ty)
      emit(fg, t + " = " + a + " " + op + " " + b + ";")
      return t
    }
    return "(" + a + " " + op + " " + b + ")"
  }
  if k == K_STR {
    if op == "+" {
      let t = new_root(fg)
      emit(fg, t + " = " + c_fname(g, "__str_concat") + "(" + a + ", " + b + ");")
      return t
    }
    if op != "==" && op != "!=" { return "(" + c_fname(g, "__str_cmp") + "(" + a + ", " + b + ") " + op + " 0)" }
    let t = tmp(fg, Type.Bool)
    var not = ""
    if op == "!=" { not = "!" }
    emit(fg, t + " = " + not + c_fname(g, "__str_eq") + "(" + a + ", " + b + ");")
    return t
  }
  // Bool and payload-free enums
  return "(" + a + " " + op + " " + b + ")"
}

fn gen_call(fg: FnGen, e: Expr, callee: Expr, call_args: [Arg], line: Str) -> Str {
  let g = fg.g
  if e.ck == CK_CLOSURE {
    let cl = gen_expr(fg, callee)
    let atoms = [cl]
    for x in call_args { push(atoms, gen_expr(fg, x.value)) }
    let ft = fn_of(callee.ty)
    return result(fg, e.ty, "((" + sig_of(g, ft.params, ft.ret, true) + ")(intptr_t)" + cl + "->s[0].i)(" + join(atoms, ", ") + ")")
  }
  let a: [Str] = []
  for x in call_args { push(a, gen_expr(fg, x.value)) }
  if e.ck == CK_FN {
    var note = ""
    if !fg.f.prelude {
      match map_get(g.ck.fns, e.ref) {
        some(callee_fn) {
          // a standard function has no source lines of its own: remember where the program called it
          if callee_fn.prelude { note = "ink_user_loc = " + loc(fg, e.pos) + ", " }
        }
        none { }
      }
    }
    if len(note) > 0 { return result(fg, e.ty, "(" + note + c_fname(g, e.ref) + "(" + join(a, ", ") + "))") }
    if !fg.f.prelude {
      // a call between functions of the program: recorded for the call path of a trap (only with -DINK_TRACE)
      var wrap = "INK_CALL("
      if tk(e.ty) == K_UNIT || tk(e.ty) == K_NEVER { wrap = "INK_CALLV(" }
      return result(fg, e.ty, wrap + loc(fg, e.pos) + ", " + c_fname(g, e.ref) + "(" + join(a, ", ") + "))")
    }
    return result(fg, e.ty, c_fname(g, e.ref) + "(" + join(a, ", ") + ")")
  }
  if e.ck == CK_STRUCT || e.ck == CK_VARIANT {
    let types: [Type] = []
    if e.ck == CK_VARIANT { push(types, Type.Int) }
    for x in call_args { push(types, x.value.ty) }
    let t = new_root(fg)
    emit(fg, t + " = ink_obj(" + Str(len(types)) + ", " + map_for(g, types) + ");")
    var base = 0
    if e.ck == CK_VARIANT {
      emit(fg, t + "->s[0].i = " + Str(e.num) + ";")
      base = 1
    }
    for i in 0..len(a) { emit(fg, t + "->s[" + Str(i + base) + "] = " + to_val(g, call_args[i].value.ty, a[i]) + ";") }
    return t
  }
  if e.ck == CK_CONV {
    if e.ref == "i2f" { return "((double)" + a[0] + ")" }
    if e.ref == "f2i" { return result(fg, e.ty, "ink_f2i(" + a[0] + ", " + line + ")") }
    if e.ref == "i2s" { return result(fg, e.ty, c_fname(g, "__int_to_str") + "(" + a[0] + ")") }
    if e.ref == "f2s" { return result(fg, e.ty, c_fname(g, "__float_to_str") + "(" + a[0] + ")") }
    return result(fg, e.ty, c_fname(g, "__bool_to_str") + "(" + a[0] + ")")
  }
  let name = e.ref
  if e.ck == CK_BUILTIN {
    var at = Type.Unit
    if len(call_args) > 0 { at = call_args[0].value.ty }
    if name == "len" {
      if tk(at) == K_STR { return "((int64_t)" + a[0] + "->n)" }
      return result(fg, e.ty, a[0] + "->s[1].i")
    }
    if name == "push" {
      let elem = inner_of(at)
      emit(fg, "ink_push(" + a[0] + ", " + to_val(g, elem, a[1]) + ", " + elem_kind(g, elem) + ");")
      return "0"
    }
    if name == "pop" {
      let elem = inner_of(at)
      return result(fg, e.ty, from_slot(g, elem, "ink_pop(" + a[0] + ", " + elem_kind(g, elem) + ", " + line + ")"))
    }
    if name == "unwrap" {
      let it = inner_of(at)
      if tk(at) == K_RES {
        emit(fg, "if (" + a[0] + "->s[0].p) {")
        indent(fg)
        panic_with(fg, a[0] + "->s[0].p", line)
        dedent(fg)
        emit(fg, "}")
        return result(fg, e.ty, from_slot(g, it, a[0] + "->s[1]"))
      }
      emit(fg, "if (" + a[0] + " == NULL) ink_trap(5, " + line + ");")
      if is_ref(g, it) { return a[0] }
      return result(fg, e.ty, from_slot(g, it, a[0] + "->s[0]"))
    }
    if name == "panic" {
      panic_with(fg, a[0], line)
      return ""
    }
    if name == "exit" {
      emit(fg, "ink_exit(" + a[0] + ");")
      return ""
    }
    if name == "assert" {
      emit(fg, "if (!" + a[0] + ") {")
      indent(fg)
      panic_with(fg, a[1], line)
      dedent(fg)
      emit(fg, "}")
      return "0"
    }
    if name == "ok" {
      let it = inner_of(e.ty)
      let t = new_root(fg)
      emit(fg, t + " = ink_obj(2, " + map_for(g, [Type.Str, it]) + ");")
      emit(fg, t + "->s[1] = " + to_val(g, it, a[0]) + ";")
      return t
    }
    if name == "err" {
      let t = new_root(fg)
      emit(fg, t + " = ink_obj(2, " + map_for(g, [Type.Str, inner_of(e.ty)]) + ");")
      emit(fg, t + "->s[0].p = " + a[0] + ";")
      return t
    }
    // sqrt, floor, ceil
    return name + "(" + a[0] + ")"
  }
  // intrinsics (prelude only)
  if name == "__str_new" { return result(fg, e.ty, "ink_str_new(" + a[0] + ", " + line + ")") }
  if name == "__str_set" {
    emit(fg, "BYTES(" + a[0] + ")[" + a[1] + "] = (uint8_t)" + a[2] + ";")
    return "0"
  }
  if name == "__str_copy" {
    emit(fg, "memmove(BYTES(" + a[0] + ") + " + a[1] + ", BYTES(" + a[2] + ") + " + a[3] + ", (size_t)" + a[4] + ");")
    return "0"
  }
  if name == "__mem8" {
    emit(fg, "ink_st8(" + a[0] + ", " + a[1] + ");")
    return "0"
  }
  if name == "__mem32" {
    emit(fg, "ink_st32(" + a[0] + ", " + a[1] + ");")
    return "0"
  }
  if name == "__load8" { return result(fg, e.ty, "ink_ld8(" + a[0] + ")") }
  if name == "__load32" { return result(fg, e.ty, "(int64_t)ink_ld32(" + a[0] + ")") }
  if name == "__load64" { return result(fg, e.ty, "ink_ld64(" + a[0] + ")") }
  if name == "__f64_bits" { return "ink_bits(" + a[0] + ")" }
  if name == "__f64_from_bits" { return "ink_from_bits(" + a[0] + ")" }
  // an open File may be shared by threads: its reads, writes and closing take the lock
  if name == "__ffd_write" { return result(fg, e.ty, "INK_LOCKED(ink_fd_write(" + join(a, ", ") + "))") }
  if name == "__ffd_read" { return result(fg, e.ty, "INK_LOCKED(ink_fd_read(" + join(a, ", ") + "))") }
  if name == "__fd_write" || name == "__pfd_write" { return result(fg, e.ty, "ink_fd_write(" + join(a, ", ") + ")") }
  if name == "__fd_read" || name == "__pfd_read" { return result(fg, e.ty, "ink_fd_read(" + join(a, ", ") + ")") }
  if name == "__clock" { return result(fg, e.ty, "ink_clock(" + a[0] + ")") }
  if name == "__wall" { return result(fg, e.ty, "ink_wall(" + a[0] + ")") }
  if name == "__sleep" { return result(fg, e.ty, "ink_sleep(" + a[0] + ")") }
  if name == "__append_ok" { return "1" }
  if name == "__mem_stat" { return result(fg, e.ty, "ink_mem_stat(" + a[0] + ")") }
  if name == "__file_remove" { return result(fg, e.ty, "ink_file_remove(" + a[0] + ", " + a[1] + ")") }
  if name == "__file_op" { return result(fg, e.ty, "INK_LOCKED(ink_file_op(" + join(a, ", ") + "))") }
  if name == "__dir_entry" { return result(fg, e.ty, "ink_dir_entry(" + join(a, ", ") + ")") }
  if name == "__fd_close" || name == "__pfd_close" { return result(fg, e.ty, "INK_LOCKED(ink_fd_close(" + a[0] + "))") }
  if name == "__env_get" { return result(fg, e.ty, "ink_env_get(" + join(a, ", ") + ")") }
  if starts_with(name, "__thread_") || starts_with(name, "__chan_") {
    fg.g.uses_thread = true
    return result(fg, e.ty, "ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + ")")
  }
  // calls that claim a slot in a table of the process: one thread at a time
  if name == "__path_open" { return result(fg, e.ty, "INK_LOCKED(ink_path_open(" + a[0] + ", " + a[1] + ", " + a[2] + "))") }
  if name == "__proc_open" {
    fg.g.uses_proc = true
    return result(fg, e.ty, "INK_LOCKED(ink_proc_open(" + join(a, ", ") + "))")
  }
  if name == "__dev_open" || name == "__ffi_open" || name == "__net_listen" {
    if name == "__dev_open" { fg.g.uses_dev = true }
    if name == "__ffi_open" { fg.g.uses_ffi = true }
    if name == "__net_listen" { fg.g.uses_net = true }
    return result(fg, e.ty, "INK_LOCKED(ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + "))")
  }
  if starts_with(name, "__ffi_") {
    fg.g.uses_ffi = true
    return result(fg, e.ty, "ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + ")")
  }
  if name == "__dev_ms" { return result(fg, e.ty, "ink_dev_ms()") }
  if starts_with(name, "__dev_") {
    fg.g.uses_dev = true
    return result(fg, e.ty, "ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + ")")
  }
  if starts_with(name, "__proc_") {
    fg.g.uses_proc = true
    return result(fg, e.ty, "ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + ")")
  }
  if name == "__args_sizes" { return result(fg, e.ty, "ink_args_sizes(" + a[0] + ", " + a[1] + ")") }
  if name == "__args_get" { return result(fg, e.ty, "ink_args_get(" + a[0] + ", " + a[1] + ")") }
  if name == "__random" { return result(fg, e.ty, "ink_random(" + a[0] + ", " + a[1] + ")") }
  if starts_with(name, "__net_") {
    fg.g.uses_net = true
    return result(fg, e.ty, "ink_" + substr(name, 2, len(name)) + "(" + join(a, ", ") + ")")
  }
  panic("cgen: unknown call " + name)
}

// ---- statements -------------------------------------------------------------

// ---- loop versioning ----------------------------------------------------------
// An innermost `for j in a..b` loop whose body cannot change any array length
// (no calls, no allocation) and that reads or writes `xs[j]` / `xs[k + j]`
// with loop-invariant xs and k is emitted twice. Before the loop one test
// proves that every such index is in bounds and that its arithmetic cannot
// overflow for the whole range; if so, a version without those checks runs
// (which the C compiler can vectorize), otherwise the fully checked loop runs.
// A trap therefore still happens exactly where it would have happened.
//
// The unchecked version is only sound because of rules enforced elsewhere; if
// one of them is ever relaxed, this optimization has to be revisited:
//  * a loop variable cannot be assigned (E0307), and there is no shadowing;
//  * constants are literals (E0313), so evaluating one early cannot trap or allocate;
//  * function values capture by value, so no closure can change a local;
//  * the garbage collector never moves objects, and nothing in the accepted
//    body can allocate, call a function, or assign an array or a struct field
//    holding one (only Int, Float and Bool targets are accepted).

fn lv_changed(stmts: [Stmt], changed: [Bool]) {
  for s in stmts {
    match s.kind {
      StmtKind.Let(_, _, _, _) { changed[s.local] = true }
      StmtKind.Assign(_, target, _) {
        match target.kind {
          ExprKind.Ident(_) { changed[target.num] = true }
          _ { }
        }
      }
      StmtKind.If(_, then, els) {
        lv_changed(then, changed)
        match els {
          some(b) { lv_changed(b, changed) }
          none { }
        }
      }
      _ { }
    }
  }
}

fn lv_scalar(t: Type) -> Bool {
  let k = tk(t)
  return k == K_INT || k == K_FLOAT || k == K_BOOL
}

// Expressions that cannot call, allocate or change an array.
fn lv_expr_ok(e: Expr) -> Bool {
  match e.kind {
    ExprKind.IntLit(_) { return true }
    ExprKind.FloatLit(_) { return true }
    ExprKind.BoolLit(_) { return true }
    ExprKind.Ident(_) { return e.sym == SYM_LOCAL || e.sym == SYM_CONST }
    ExprKind.Unary(_, inner) { return lv_expr_ok(inner) }
    ExprKind.Binary(op, l, r) {
      if op == "??" || op == "?:" || op == ":" || !lv_scalar(e.oty) { return false }
      return lv_expr_ok(l) && lv_expr_ok(r)
    }
    ExprKind.Index(base, idx) { return tk(base.ty) == K_ARRAY && lv_expr_ok(base) && lv_expr_ok(idx) }
    ExprKind.Field(base, _) { return e.ck == CK_FIELD && lv_expr_ok(base) }
    ExprKind.Call(_, call_args) {
      var pure = false
      if e.ck == CK_CONV { pure = e.ref == "i2f" || e.ref == "f2i" }
      if e.ck == CK_BUILTIN { pure = e.ref == "sqrt" || e.ref == "floor" || e.ref == "ceil" || e.ref == "len" }
      if !pure { return false }
      for a in call_args {
        if !lv_expr_ok(a.value) { return false }
      }
      return true
    }
    _ { return false }
  }
}

fn lv_stmts_ok(stmts: [Stmt]) -> Bool {
  for s in stmts {
    match s.kind {
      StmtKind.Let(_, _, _, init) {
        if !lv_expr_ok(init) { return false }
      }
      StmtKind.Assign(_, target, value) {
        if !lv_scalar(target.ty) || !lv_expr_ok(target) || !lv_expr_ok(value) { return false }
      }
      StmtKind.If(cond, then, els) {
        if !lv_expr_ok(cond) || !lv_stmts_ok(then) { return false }
        match els {
          some(b) {
            if !lv_stmts_ok(b) { return false }
          }
          none { }
        }
      }
      _ { return false }
    }
  }
  return true
}

// An Int expression whose value is the same in every iteration.
fn lv_invariant(e: Expr, changed: [Bool]) -> Bool {
  match e.kind {
    ExprKind.IntLit(_) { return true }
    ExprKind.Ident(_) { return tk(e.ty) == K_INT && (e.sym == SYM_CONST || (e.sym == SYM_LOCAL && !changed[e.num])) }
    ExprKind.Binary(op, l, r) {
      return tk(e.oty) == K_INT && (op == "+" || op == "-" || op == "*") && lv_invariant(l, changed) && lv_invariant(r, changed)
    }
    _ { return false }
  }
}

fn lv_is_local(e: Expr, id: Int) -> Bool {
  match e.kind {
    ExprKind.Ident(_) { return e.sym == SYM_LOCAL && e.num == id }
    _ { return false }
  }
}

struct LvCand { node: Expr, arr: Expr, has_base: Bool, base: Expr }

// If e is `xs[j]`, `xs[k + j]` or `xs[j + k]` (see above), adds it to cands.
fn lv_candidate(e: Expr, changed: [Bool], loop_local: Int, cands: [LvCand]) {
  match e.kind {
    ExprKind.Index(arr, idx) {
      let k = tk(e.ty)
      if tk(arr.ty) != K_ARRAY || (k != K_INT && k != K_FLOAT) { return }
      match arr.kind {
        ExprKind.Ident(_) {
          if arr.sym != SYM_LOCAL || changed[arr.num] { return }
        }
        _ { return }
      }
      if lv_is_local(idx, loop_local) {
        push(cands, LvCand(node: e, arr: arr, has_base: false, base: idx))
        return
      }
      match idx.kind {
        ExprKind.Binary(op, l, r) {
          if op != "+" || tk(idx.oty) != K_INT { return }
          if lv_is_local(r, loop_local) && lv_invariant(l, changed) {
            push(cands, LvCand(node: e, arr: arr, has_base: true, base: l))
          } else if lv_is_local(l, loop_local) && lv_invariant(r, changed) {
            push(cands, LvCand(node: e, arr: arr, has_base: true, base: r))
          }
        }
        _ { }
      }
    }
    _ { }
  }
}

fn lv_find_expr(e: Expr, changed: [Bool], loop_local: Int, cands: [LvCand]) {
  lv_candidate(e, changed, loop_local, cands)
  match e.kind {
    ExprKind.Unary(_, inner) { lv_find_expr(inner, changed, loop_local, cands) }
    ExprKind.Binary(_, l, r) {
      lv_find_expr(l, changed, loop_local, cands)
      lv_find_expr(r, changed, loop_local, cands)
    }
    ExprKind.Index(base, idx) {
      lv_find_expr(base, changed, loop_local, cands)
      lv_find_expr(idx, changed, loop_local, cands)
    }
    ExprKind.Field(base, _) { lv_find_expr(base, changed, loop_local, cands) }
    ExprKind.Call(_, call_args) {
      for a in call_args { lv_find_expr(a.value, changed, loop_local, cands) }
    }
    _ { }
  }
}

fn lv_find(stmts: [Stmt], changed: [Bool], loop_local: Int, cands: [LvCand]) {
  for s in stmts {
    match s.kind {
      StmtKind.Let(_, _, _, init) { lv_find_expr(init, changed, loop_local, cands) }
      StmtKind.Assign(_, target, value) {
        lv_find_expr(target, changed, loop_local, cands)
        lv_find_expr(value, changed, loop_local, cands)
      }
      StmtKind.If(cond, then, els) {
        lv_find_expr(cond, changed, loop_local, cands)
        lv_find(then, changed, loop_local, cands)
        match els {
          some(b) { lv_find(b, changed, loop_local, cands) }
          none { }
        }
      }
      _ { }
    }
  }
}

// Value of an invariant expression, computed without trapping: overflow sets `bad`.
fn lv_eval(fg: FnGen, e: Expr, bad: Str) -> Str {
  match e.kind {
    ExprKind.Binary(op, l, r) {
      let a = lv_eval(fg, l, bad)
      let b = lv_eval(fg, r, bad)
      let t = tmp(fg, Type.Int)
      var helper = "ink_mulo"
      if op == "+" { helper = "ink_addo" }
      if op == "-" { helper = "ink_subo" }
      emit(fg, bad + " |= " + helper + "(" + a + ", " + b + ", &" + t + ");")
      return t
    }
    _ { return gen_expr(fg, e) }
  }
}

// Emits the loop `for (; i < end; i++) body`, in two versions when that pays off.
fn gen_for_loop(fg: FnGen, s: Stmt, i: Str, end: Str, body: [Stmt]) {
  let cands: [LvCand] = []
  if !fg.fast && lv_stmts_ok(body) {
    let changed = [false; len(fg.f.locals)]
    changed[s.local] = true
    lv_changed(body, changed)
    lv_find(body, changed, s.local, cands)
  }
  if len(cands) == 0 || len(cands) > 12 {
    emit(fg, "for (; " + i + " < " + end + "; " + i + "++) {")
    gen_block(fg, body)
    emit(fg, "}")
    return
  }
  let bad = tmp(fg, Type.Int)
  let last = tmp(fg, Type.Int)
  emit(fg, bad + " = ink_subo(" + end + ", 1, &" + last + ");")
  let conds = [i + " < " + end]
  let setup: [Str] = []
  for c in cands {
    let arr = fg.lname[c.arr.num]
    let lo = tmp(fg, Type.Int)
    let hi = tmp(fg, Type.Int)
    var index = i
    if c.has_base {
      let base = lv_eval(fg, c.base, bad)
      emit(fg, bad + " |= ink_addo(" + base + ", " + i + ", &" + lo + ") | ink_addo(" + base + ", " + last + ", &" + hi + ");")
      index = base + " + " + i
    } else {
      emit(fg, lo + " = " + i + "; " + hi + " = " + last + ";")
    }
    push(conds, lo + " >= 0 && " + hi + " < " + arr + "->s[1].i")
    let data = "d" + Str(fg.n_fast)
    fg.n_fast += 1
    push(setup, "Val* " + data + " = " + arr + "->s[0].p->s;")
    c.node.fx = len(fg.fast_place)
    push(fg.fast_place, data + "[" + index + "]")
  }
  emit(fg, "if (" + join(conds, " && ") + " && !" + bad + ") {")
  indent(fg)
  for line in setup { emit(fg, line) }
  emit(fg, "for (; " + i + " < " + end + "; " + i + "++) {")
  fg.fast = true
  gen_block(fg, body)
  fg.fast = false
  emit(fg, "}")
  dedent(fg)
  emit(fg, "} else {")
  indent(fg)
  emit(fg, "for (; " + i + " < " + end + "; " + i + "++) {")
  gen_block(fg, body)
  emit(fg, "}")
  dedent(fg)
  emit(fg, "}")
  for c in cands { c.node.fx = -1 }
}

fn gen_block(fg: FnGen, stmts: [Stmt]) {
  indent(fg)
  for s in stmts { gen_stmt(fg, s) }
  dedent(fg)
}

fn gen_stmt(fg: FnGen, s: Stmt) {
  // Root temporaries are only needed while their statement runs.
  let mark = fg.root_top
  gen_stmt1(fg, s)
  fg.root_top = mark
}

fn gen_stmt1(fg: FnGen, s: Stmt) {
  let g = fg.g
  let line = loc(fg, s.pos)
  match s.kind {
    StmtKind.Let(_, name, _, init) {
      let a = gen_expr(fg, init)
      if len(a) > 0 && name != "_" { emit(fg, fg.lname[s.local] + " = " + a + ";") }
    }
    StmtKind.Assign(op, target, value) { gen_assign(fg, s, op, target, value, line) }
    StmtKind.If(cond, then, els) {
      let cv = gen_expr(fg, cond)
      emit(fg, "if (" + cv + ") {")
      gen_block(fg, then)
      match els {
        some(b) {
          emit(fg, "} else {")
          gen_block(fg, b)
        }
        none { }
      }
      emit(fg, "}")
    }
    StmtKind.While(cond, body) {
      emit(fg, "for (;;) {")
      indent(fg)
      let cv = gen_expr(fg, cond)
      emit(fg, "if (!" + cv + ") break;")
      dedent(fg)
      gen_block(fg, body)
      emit(fg, "}")
    }
    StmtKind.For(_, from, to, body) {
      let i = fg.lname[s.local]
      let end = tmp(fg, Type.Int)
      emit(fg, i + " = " + gen_expr(fg, from) + ";")
      emit(fg, end + " = " + gen_expr(fg, to) + ";")
      gen_for_loop(fg, s, i, end, body)
    }
    StmtKind.ForIn(_, iter, body) {
      let elem = inner_of(iter.ty)
      let a = new_root(fg)
      let i = tmp(fg, Type.Int)
      emit(fg, a + " = " + gen_expr(fg, iter) + ";")
      emit(fg, "for (" + i + " = 0; " + i + " < " + a + "->s[1].i; " + i + "++) {")
      emit(fg, "  " + fg.lname[s.local] + " = " + elem_read(g, elem, a, i) + ";")
      gen_block(fg, body)
      emit(fg, "}")
    }
    StmtKind.Return(value) {
      match value {
        none { emit_return(fg, "") }
        some(v) {
          let a = gen_expr(fg, v)
          if len(a) > 0 { emit_return(fg, a) }
        }
      }
    }
    StmtKind.Break { emit(fg, "break;") }
    StmtKind.Continue { emit(fg, "continue;") }
    StmtKind.ExprStmt(e) {
      let v = gen_expr(fg, e)
      // a call whose value is dropped must still be made
      if len(v) > 0 && tk(e.ty) != K_UNIT && tk(e.ty) != K_NEVER { emit(fg, "(void)(" + v + ");") }
    }
    StmtKind.Match(subject, arms) { gen_match(fg, s, subject, arms) }
  }
}

fn gen_assign(fg: FnGen, s: Stmt, op: Str, target: Expr, value: Expr, line: Str) {
  let g = fg.g
  let bop = substr(op, 0, len(op) - 1)
  match target.kind {
    ExprKind.Ident(_) {
      let v = fg.lname[target.num]
      let rhs = gen_expr(fg, value)
      if len(rhs) == 0 { return }
      if op == "=" {
        emit(fg, v + " = " + rhs + ";")
      } else {
        emit(fg, v + " = " + compound(fg, bop, s.oty, v, rhs, line) + ";")
      }
    }
    ExprKind.Field(base, _) {
      let obj = gen_expr(fg, base)
      let place = obj + "->s[" + Str(target.num) + "]." + slot_of(g, target.ty)
      if op == "=" {
        let rhs = gen_expr(fg, value)
        if len(rhs) > 0 { emit(fg, place + " = " + rhs + ";") }
        return
      }
      let cur = tmp(fg, target.ty)
      emit(fg, cur + " = " + from_slot(g, target.ty, obj + "->s[" + Str(target.num) + "]") + ";")
      let rhs = gen_expr(fg, value)
      if len(rhs) == 0 { return }
      emit(fg, place + " = " + compound(fg, bop, s.oty, cur, rhs, line) + ";")
    }
    ExprKind.Index(base, idx) {
      let elem = target.ty
      if fg.fast && target.fx >= 0 {
        let fplace = fg.fast_place[target.fx] + "." + slot_of(g, elem)
        if op == "=" {
          let rhs = gen_expr(fg, value)
          if len(rhs) == 0 { return }
          emit(fg, fplace + " = " + rhs + ";")
          return
        }
        let cur = tmp(fg, elem)
        emit(fg, cur + " = " + fplace + ";")
        let rhs = gen_expr(fg, value)
        if len(rhs) == 0 { return }
        emit(fg, fplace + " = " + compound(fg, bop, s.oty, cur, rhs, line) + ";")
        return
      }
      let a = gen_expr(fg, base)
      let i = gen_expr(fg, idx)
      let place = elem_place(g, elem, a, i)
      if op == "=" {
        let rhs = gen_expr(fg, value)
        if len(rhs) == 0 { return }
        emit(fg, "INK_BOUNDS(" + a + ", " + i + ", " + line + ");")
        emit(fg, place + " = " + rhs + ";")
        return
      }
      emit(fg, "INK_BOUNDS(" + a + ", " + i + ", " + line + ");")
      let cur = tmp(fg, elem)
      emit(fg, cur + " = " + elem_read(g, elem, a, i) + ";")
      let rhs = gen_expr(fg, value)
      if len(rhs) == 0 { return }
      let v = compound(fg, bop, s.oty, cur, rhs, line)
      emit(fg, "INK_BOUNDS(" + a + ", " + i + ", " + line + ");") // the right-hand side may have changed the length
      emit(fg, place + " = " + v + ";")
    }
    _ { panic("cgen: invalid assignment target") }
  }
}

fn gen_match(fg: FnGen, s: Stmt, subject: Expr, arms: [Arm]) {
  let g = fg.g
  let st = subject.ty
  let m = gen_expr(fg, subject)
  var first = true
  for arm in arms {
    var cond = ""
    let binds: [Str] = []
    match arm.pat {
      Pattern.Wild(_) { }
      Pattern.NoneP(_) { cond = m + " == NULL" }
      Pattern.SomeP(_, _) {
        cond = m + " != NULL"
        if arm.locals[0] >= 0 {
          let it = inner_of(st)
          if is_ref(g, it) {
            push(binds, fg.lname[arm.locals[0]] + " = " + m + ";")
          } else {
            push(binds, fg.lname[arm.locals[0]] + " = " + from_slot(g, it, m + "->s[0]") + ";")
          }
        }
      }
      Pattern.OkP(_, _) {
        cond = m + "->s[0].p == NULL"
        if arm.locals[0] >= 0 { push(binds, fg.lname[arm.locals[0]] + " = " + from_slot(g, inner_of(st), m + "->s[1]") + ";") }
      }
      Pattern.ErrP(_, _) {
        cond = m + "->s[0].p != NULL"
        if arm.locals[0] >= 0 { push(binds, fg.lname[arm.locals[0]] + " = " + m + "->s[0].p;") }
      }
      Pattern.Variant(_, _, _, _) {
        let en = unwrap(map_get(g.ck.enums, s.ename))
        if en.plain {
          cond = m + " == " + Str(arm.tag)
        } else {
          cond = m + "->s[0].i == " + Str(arm.tag)
        }
        let fields = en.variants[arm.tag].fields
        for i in 0..len(arm.locals) {
          if arm.locals[i] >= 0 { push(binds, fg.lname[arm.locals[i]] + " = " + from_slot(g, fields[i], m + "->s[" + Str(i + 1) + "]") + ";") }
        }
      }
    }
    if len(cond) == 0 {
      if first { emit(fg, "{") } else { emit(fg, "} else {") }
    } else if first {
      emit(fg, "if (" + cond + ") {")
    } else {
      emit(fg, "} else if (" + cond + ") {")
    }
    first = false
    for b in binds { emit(fg, "  " + b) }
    gen_block(fg, arm.body)
  }
  emit(fg, "}")
}

// ---- functions and the whole program ------------------------------------------

fn gen_fn(g: CGen, f: FnInfo, cname: Str) {
  let decls: [Str] = []
  let lname: [Str] = []
  let out: [Str] = []
  let fast_place: [Str] = []
  let fg = FnGen(g: g, f: f, decls: decls, lname: lname, out: out, ind: "  ", n_roots: 0, root_top: 0, n_tmp: 0, fast: false, fast_place: fast_place, n_fast: 0)
  let n_params = len(f.params)
  let entry: [Str] = []
  // Ink locals: references live in root slots, everything else in C locals.
  for id in 0..len(f.locals) {
    let ty = f.locals[id]
    let k = tk(ty)
    if k != K_ERR && k != K_NEVER && k != K_UNIT && is_ref(g, ty) {
      let slot = new_root(fg)
      push(lname, slot)
      if id < n_params { push(entry, slot + " = p" + Str(id) + ";") }
    } else if id < n_params {
      push(lname, "p" + Str(id))
    } else {
      push(lname, "l" + Str(id))
      var ct = "int32_t"
      if k == K_FLOAT { ct = "double" }
      if k == K_INT { ct = "int64_t" }
      push(decls, ct + " l" + Str(id) + " = 0;")
    }
  }
  for k in 0..len(f.captures) {
    let cap = f.captures[k]
    push(entry, lname[cap.inner] + " = " + from_slot(g, f.locals[cap.inner], "self->s[" + Str(k + 1) + "]") + ";")
  }
  gen_block(fg, f.decl.body)
  // gen_block indents once more than the function body needs; that is harmless.
  let params: [Str] = []
  if f.is_lambda { push(params, "Obj* self") }
  for i in 0..n_params { push(params, c_type(g, f.params[i].ty) + " p" + Str(i)) }
  var plist = join(params, ", ")
  if len(params) == 0 { plist = "void" }
  let proto = "static " + ret_type(g, f.ret) + " " + cname + "(" + plist + ")"
  push(g.protos, proto + ";")
  let lines = [proto + " {"]
  let frame = (fg.n_roots + len(decls) + fg.n_fast) * 8 + 1024 // every local, temporary and cached pointer is at most 8 bytes
  if frame > 65536 { push(lines, "  INK_ENTER_BIG(" + Str(frame) + ");") }
  if fg.n_roots > 0 {
    push(lines, "  Obj* r[" + Str(fg.n_roots) + "] = { 0 }; Frame fr = { ink_top, r, " + Str(fg.n_roots) + " }; ink_top = &fr;")
    push(lines, "#define INK_LEAVE() (ink_top = fr.prev)")
  } else {
    push(lines, "#define INK_LEAVE() ((void)0)")
  }
  if f.is_lambda { push(lines, "  (void)self;") }
  push(lines, "  INK_ENTER();")
  for d in decls { push(lines, "  " + d) }
  for en in entry { push(lines, "  " + en) }
  for o in out { push(lines, o) }
  if tk(f.ret) == K_UNIT {
    push(lines, "  INK_LEAVE();")
  } else {
    push(lines, "  ink_trap(0, 0);") // unreachable: every path returns (checked by the compiler)
  }
  push(lines, "#undef INK_LEAVE")
  push(lines, "}")
  push(g.bodies, join(lines, "\n"))
}

fn c_string(s: Str) -> Str { return json_str(s) }

// Generates the C source of a checked program. `files` are the user source
// files (index 0 is the root file).
fn generate_c(ck: Checker, files: [Str]) -> Str {
  let statics: [Str] = []
  let protos: [Str] = []
  let bodies: [Str] = []
  let inits: [Str] = []
  let g = CGen(uses_net: false, uses_proc: false, uses_dev: false, uses_ffi: false, uses_thread: false, ck: ck, files: files, idents: map_new(), statics: statics, maps: map_new(), strs: map_new(), singles: map_new(),
    fn_refs: map_new(), protos: protos, bodies: bodies, inits: inits, lambda_count: 0)

  // Only functions reachable from main are generated.
  let reach: Map<Bool> = map_new()
  let work: [FnInfo] = []
  var has_main = false
  match map_get(ck.fns, "main") {
    some(m) {
      if !m.prelude {
        has_main = true
        map_set(reach, "main", true)
        push(work, m)
      }
    }
    none { }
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
  for f in ck.fn_order {
    if map_has(reach, f.name) { gen_fn(g, f, c_fname(g, f.name)) }
  }

  let file_names: [Str] = []
  for f in files { push(file_names, c_string(f)) }
  var net_define = ""
  if g.uses_net { net_define = "#define INK_USE_NET 1 /* on Windows link with -lws2_32 */" }
  var proc_define = ""
  if g.uses_proc { proc_define = "#define INK_USE_PROC 1" }
  if g.uses_dev { proc_define = proc_define + "\n#define INK_USE_DEV 1" }
  if g.uses_ffi { proc_define = proc_define + "\n#define INK_USE_FFI 1 /* on older Unix systems link with -ldl */" }
  if g.uses_thread { proc_define = proc_define + "\n#define INK_USE_THREAD 1 /* on Unix systems link with -pthread */" }
  let out = [
    "/* Generated by the Ink compiler (C back end). Do not edit. */",
    "/* Build: cc -O2 -ffp-contract=off this-file.c -o program   (add -lm on Unix) */",
    "static const char* const ink_files[] = { " + join(file_names, ", ") + " };",
    "enum { INK_NFILES = " + Str(len(files)) + " };",
    net_define,
    proc_define,
    runtime_text(),
    join(g.statics, "\n"),
    join(g.protos, "\n"),
    join(g.bodies, "\n\n"),
    "int main(int argc, char** argv) {",
    "  char base;",
    "  ink_stack_base = &base; ink_init(argc, argv);"
  ]
  for i in g.inits { push(out, "  " + i) }
  if has_main { push(out, "  " + c_fname(g, "main") + "();") }
  push(out, "  fflush(stdout);")
  push(out, "  return 0;")
  push(out, "}")
  push(out, "")
  return join(out, "\n")
}
