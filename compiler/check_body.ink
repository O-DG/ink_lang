// Type and effect checker, part 2: expressions, statements and function bodies.
import "checker.ink"

fn ident_name(e: Expr) -> Str {
  match e.kind {
    ExprKind.Ident(n) { return n }
    _ { return "" }
  }
}

// ---- scopes -----------------------------------------------------------------

fn find_in(sc: [Map<Local>], name: Str) -> Local? {
  var i = len(sc) - 1
  while i >= 0 {
    match map_get(sc[i], name) {
      some(l) { return some(l) }
      none { }
    }
    i -= 1
  }
  return none
}

// True if `name` is a variable visible here (without capturing it).
fn visible(c: Checker, name: Str) -> Bool {
  match find_in(c.scopes, name) {
    some(_) { return true }
    none { }
  }
  for cx in c.ctxs {
    match find_in(cx.scopes, name) {
      some(_) { return true }
      none { }
    }
  }
  return false
}

// Finds a local variable. Inside an anonymous function, a variable of an
// enclosing function is captured by value (it must be immutable).
fn lookup(c: Checker, name: Str, pos: Pos) -> Local?! {
  match find_in(c.scopes, name) {
    some(l) { return ok(some(l)) }
    none { }
  }
  return capture(c, len(c.ctxs) - 1, name, c.cur, c.scopes, pos)
}

fn capture(c: Checker, level: Int, name: Str, into_f: FnInfo, into_scopes: [Map<Local>], pos: Pos) -> Local?! {
  if level < 0 { return ok(none) }
  let cx = c.ctxs[level]
  var outer = find_in(cx.scopes, name)
  match outer {
    none { outer = try capture(c, level - 1, name, cx.f, cx.scopes, pos) }
    some(_) { }
  }
  match outer {
    none { return ok(none) }
    some(o) {
      if o.defining {
        return fail(c.diags, "E0200", "'" + name + "' is used before the match gives it a value", pos,
          "an arm of `let " + name + " = match ...` cannot read " + name + " itself, also not in an anonymous function")
      }
      if o.is_mut {
        return fail(c.diags, "E0317", "anonymous function cannot use mutable variable '" + name + "' from the enclosing function", pos,
          "an anonymous function may use only `let` variables of the enclosing function: bind it first (let " + name + "_now = " + name + ") and use that name (an array, map or struct is still the same one, not a copy), or pass it as a parameter")
      }
      let local = Local(id: len(into_f.locals), name: name, ty: o.ty, is_mut: false, defining: false, pending: false)
      push(into_f.locals, o.ty)
      push(into_f.captures, Capture(outer: o.id, inner: local.id))
      map_set(into_scopes[0], name, local)
      return ok(some(local))
    }
  }
}

fn declare(c: Checker, name: Str, ty: Type, is_mut: Bool, pos: Pos) -> Local! {
  let local = Local(id: len(c.cur.locals), name: name, ty: ty, is_mut: is_mut, defining: false, pending: false)
  push(c.cur.locals, ty)
  if name == "_" { return ok(local) }
  if starts_with(name, "__") && !c.cur.prelude { return fail(c.diags, "E0206", "names starting with '__' are reserved for the compiler", pos, "") }
  if visible(c, name) {
    return fail(c.diags, "E0202", "'" + name + "' is already defined in this function; shadowing is not allowed", pos,
      "pick a different name, or assign to the existing variable (declare it with 'var' to make it mutable)")
  }
  // Prelude locals are exempt: user declarations must never break the prelude.
  // Functions live in their own namespace (a name followed by `(` is always a
  // function), so a local may share a name with a function such as `max` or `count`.
  if !c.cur.prelude {
    let g = global_kind(c, qualify(c, name, pos.file))
    if len(g) > 0 && g != "function" && g != "built-in function" && !(g == "generic function" && prelude_fn(c, name)) {
      return fail(c.diags, "E0202", "'" + name + "' would shadow a " + g + " of the same name", pos, "pick a different variable name")
    }
  }
  map_set(c.scopes[len(c.scopes) - 1], name, local)
  return ok(local)
}

// The effects of an entry point need not be written: `main` and a `test_...` function
// without parameters get the effects of what they do. Every other function declares
// them, so a signature without `uses` still means "touches nothing outside".
// A test function that other code calls or passes around is an ordinary function.
fn infers_effects(c: Checker) -> Bool {
  if c.cur.prelude { return false }
  if c.cur.name == "main" { return true }
  // `ink test` gives the file's own main this name and puts its own main in its place
  if c.cur.name == "ink_program_main" && !contains(c.used_tests, c.cur.name) { return true }
  // a generic function is never an entry point: it is called with type arguments by other code
  if len(c.cur.decl.tparams) > 0 || find(c.cur.name, "<", 0) >= 0 { return false }
  // an anonymous function written inside one is an ordinary function value
  if c.cur.is_lambda { return false }
  return is_test_name(c.cur.name) && len(c.cur.params) == 0 && !contains(c.used_tests, c.cur.name)
}

// All the effects of a callee at once: one diagnostic names every effect that is missing.
fn need_effects(c: Checker, effs: [Str], pos: Pos, what: Str) -> Bool! {
  let missing: [Str] = []
  for eff in effs {
    if !contains(c.cur.effects, eff) { push(missing, eff) }
  }
  if len(missing) == 0 { return ok(true) }
  if len(missing) == 1 || infers_effects(c) {
    for eff in missing { let _ = try need_effect(c, eff, pos, what) }
    return ok(true)
  }
  let all: [Str] = []
  for e in c.cur.effects { push(all, e) }
  for eff in missing {
    push(all, eff)
    push(c.cur.effects, eff)
  }
  return fail(c.diags, "E0400", "'" + what + "' requires the effects '" + join(missing, "', '") + "', but function '" + c.cur.name + "' does not declare them", pos,
    "add 'uses " + join(all, ", ") + "' to the signature of '" + c.cur.name + "' (after the return type)")
}

// `test_x`, also as `module.test_x` in a file imported with `as`.
fn is_test_name(name: Str) -> Bool {
  let dot = find_last(name, ".")
  return starts_with(substr(name, dot + 1, len(name)), "test_")
}

// The name of a type as stored (a tuple as its struct, not as "(A, B)").
fn tstr_raw(t: Type) -> Str {
  match t {
    Type.Struct(n) { return n }
    _ { return tstr(t) }
  }
}

fn need_effect(c: Checker, eff: Str, pos: Pos, what: Str) -> Bool! {
  if contains(c.cur.effects, eff) { return ok(true) }
  if infers_effects(c) {
    push(c.cur.effects, eff)
    return ok(true)
  }
  let all: [Str] = []
  for e in c.cur.effects { push(all, e) }
  push(all, eff)
  // From here on the function counts as having the effect: it is reported once per
  // function, the next hint names every missing effect, and the functions that call
  // this one are told in the same run instead of the next.
  push(c.cur.effects, eff)
  if c.cur.is_lambda {
    return fail(c.diags, "E0400", "'" + what + "' requires the '" + eff + "' effect, but this anonymous function does not declare it", pos,
      "add 'uses " + join(all, ", ") + "' after its return type: `fn(...) -> T uses " + join(all, ", ") + " { ... }` (the function it is passed to or stored in must allow the effect too)")
  }
  return fail(c.diags, "E0400", "'" + what + "' requires the '" + eff + "' effect, but function '" + c.cur.name + "' does not declare it", pos,
    "add 'uses " + join(all, ", ") + "' to the signature of '" + c.cur.name + "' (after the return type)")
}

// The qualified name `module.name` if some module declares `name` ("" otherwise).
fn module_owner(c: Checker, name: Str) -> Str {
  if find(name, ".", 0) >= 0 { return "" }
  let tail = "." + name
  for k in map_keys(c.fns) {
    if ends_with(k, tail) && find(k, "<", 0) < 0 { return k }
  }
  for k in map_keys(c.structs) {
    if ends_with(k, tail) && find(k, "<", 0) < 0 { return k }
  }
  for k in map_keys(c.enums) {
    if ends_with(k, tail) && find(k, "<", 0) < 0 { return k }
  }
  for k in map_keys(c.consts) {
    if ends_with(k, tail) { return k }
  }
  for k in map_keys(c.generics) {
    if ends_with(k, tail) { return k }
  }
  return ""
}

fn mismatch<T>(c: Checker, want: Type, got: Type, pos: Pos) -> T! {
  var hint = ""
  let w = tk(want)
  let g = tk(got)
  if w == K_FLOAT && g == K_INT {
    hint = "convert explicitly with Float(x), or write the literal with a decimal point (e.g. 1.0)"
  } else if w == K_INT && g == K_FLOAT {
    hint = "Int and Float do not mix: to keep the fraction convert the Int side with Float(x); Int(x) on this value truncates toward zero"
  } else if w == K_STR && (g == K_INT || g == K_FLOAT || g == K_BOOL) {
    hint = "convert explicitly with Str(x)"
  } else if w == K_OPT && same(inner_of(want), got) {
    hint = "wrap the value: some(x)"
  } else if g == K_OPT && same(inner_of(got), want) {
    hint = "unwrap the optional with `x ?? default`, `unwrap(x)` or a `match`"
  } else if w == K_RES && same(inner_of(want), got) {
    hint = "wrap the value: ok(x)"
  } else if g == K_RES && same(inner_of(got), want) {
    hint = "this is a result (T!): use `try x` to propagate the error, or handle both cases with `match x { ok(v) { ... } err(e) { ... } }`"
  } else if w == K_BOOL && g == K_INT {
    hint = "Int is not implicitly a Bool; compare explicitly, e.g. `x != 0`"
  } else if w == K_RES && g == K_RES {
    hint = "these results hold different value types; to pass only the error on write `let _ = try x`, or make the helper fit any result: `fn fail<T>(...) -> T!`"
  } else if w == K_FN && g == K_FN && starts_with(tstr(got), tstr(want) + " uses ") {
    hint = "a function type names the effects of the functions it accepts: write the type as `" + tstr(got) + "`"
  }
  return fail(c.diags, "E0300", "type mismatch: expected " + tstr(want) + ", found " + tstr(got), pos, hint)
}

// ---- expressions ------------------------------------------------------------

// Checks an expression that must produce a value (of type `want`, if given).
// ---- modules ------------------------------------------------------------------
// A file imported `as m` declares m.name. Inside that file a global name refers
// to the file's own declaration first; elsewhere it is written m.name.

fn qualify(c: Checker, name: Str, file: Int) -> Str {
  let m = c.mods[file]
  if len(m) > 0 && len(global_kind(c, m + "." + name)) > 0 { return m + "." + name }
  return name
}

fn is_module(c: Checker, name: Str) -> Bool { return len(name) > 0 && contains(c.mods, name) }

// Rewrites `m.name` and module-local global names into their full names.
fn canon(c: Checker, e: Expr) {
  match e.kind {
    ExprKind.Ident(n) {
      // a name the parser or checker wrote (`m[k]` is map_get, `{}` map_new, ...) means
      // the standard function, also in a module that has a function of that name
      if !visible(c, n) && !e.internal {
        let q = qualify(c, n, e.pos.file)
        if q != n { e.kind = ExprKind.Ident(q) }
      }
    }
    ExprKind.Field(base, n) {
      match base.kind {
        ExprKind.Ident(a) {
          // a declaration of that name (an enum, for `Enum.Variant`) comes before a module name
          if !visible(c, a) && is_module(c, a) && len(global_kind(c, qualify(c, a, base.pos.file))) == 0 {
            e.kind = ExprKind.Ident(a + "." + n)
            return
          }
          canon(c, base)
        }
        ExprKind.Field(_, _) { canon(c, base) } // m.Enum.Variant
        _ { }
      }
    }
    _ { }
  }
}

// A function value checked against an expected function type takes that type:
// a function with fewer effects may be used where one with more is expected
// (section 7), also inside some(...), ok(...) and [f; n].
fn widen_fn(it: Type, want: Type?) -> Type {
  match want {
    some(w) {
      if tk(w) == K_FN && tk(it) == K_FN { return w }
    }
    none { }
  }
  return it
}

fn val(c: Checker, e: Expr, want: Type?, allow_never: Bool) -> Type! {
  let t = try expr(c, e, want)
  let k = tk(t)
  if k == K_UNIT { return fail(c.diags, "E0314", "this expression does not produce a value", e.pos, "the called function has no return type") }
  if k == K_NEVER && !allow_never {
    return fail(c.diags, "E0314", "this expression never produces a value (it always stops the program)", e.pos,
      "use panic(...) as a statement, after `return`, or on the right of `??`")
  }
  match want {
    some(w) {
      if !assignable(t, w) { return mismatch(c, w, t, e.pos) }
    }
    none { }
  }
  return ok(t)
}

fn expr(c: Checker, e: Expr, want: Type?) -> Type! {
  if e.pre {
    // the receiver of a method call: already checked
    e.pre = false
    return ok(e.ty)
  }
  canon(c, e)
  if c.depth >= 256 {
    return fail(c.diags, "E0101", "code is nested too deeply (more than 256 levels)", e.pos, "split deeply nested expressions or blocks into separate functions")
  }
  c.depth += 1
  let r = expr1(c, e, want)
  c.depth -= 1
  let t = try r
  e.ty = t
  return ok(t)
}

fn fn_value_type(f: FnInfo) -> Type {
  let ptypes: [Type] = []
  for p in f.params { push(ptypes, p.ty) }
  let effects: [Str] = []
  for e in f.effects { push(effects, e) }
  sort_strs(effects)
  return Type.Fn(FnType(params: ptypes, ret: f.ret, effects: effects))
}

fn unknown_variant<T>(c: Checker, ename: Str, variants: [Str], name: Str, pos: Pos) -> T! {
  let sug = closest(name, variants)
  var hint = "variants: " + join(variants, ", ")
  if len(sug) > 0 { hint = "did you mean '" + ename + "." + sug + "'?" }
  return fail(c.diags, "E0205", "enum '" + ename + "' has no variant '" + name + "'", pos, hint)
}

fn variant_names(en: EnumInfo) -> [Str] {
  let out: [Str] = []
  for v in en.variants { push(out, v.name) }
  return out
}

fn variant_index(en: EnumInfo, name: Str) -> Int {
  for i in 0..len(en.variants) {
    if en.variants[i].name == name { return i }
  }
  return -1
}

fn tstr_list(ts: [Type]) -> Str {
  let parts: [Str] = []
  for t in ts { push(parts, tstr(t)) }
  return join(parts, ", ")
}

fn first_variant(names: [Str]) -> Str {
  if len(names) > 0 { return names[0] }
  return "Variant"
}

fn expr1(c: Checker, e: Expr, want: Type?) -> Type! {
  match e.kind {
    ExprKind.IntLit(_) { return ok(Type.Int) }
    ExprKind.FloatLit(_) { return ok(Type.Float) }
    ExprKind.StrLit(_) { return ok(Type.Str) }
    ExprKind.BoolLit(_) { return ok(Type.Bool) }
    ExprKind.NoneLit {
      if wk(want) != K_OPT {
        return fail(c.diags, "E0304", "cannot infer the type of 'none' here", e.pos, "add a type annotation, e.g. `let x: Int? = none`")
      }
      return ok(unwrap(want))
    }
    ExprKind.SomeOf(inner) {
      let it = try val(c, inner, want_inner(want, K_OPT), false)
      if tk(it) == K_OPT { return fail(c.diags, "E0312", "nested optional types (T??) are not supported", e.pos, "") }
      return ok(Type.Opt(widen_fn(it, want_inner(want, K_OPT))))
    }
    ExprKind.Ident(name) { return ident_expr(c, e, name) }
    ExprKind.Field(base, name) { return field_expr(c, e, base, name, want) }
    ExprKind.Index(base, idx) {
      let bt = try val(c, base, none, false)
      let mf = map_fn(c, bt, "get")
      if len(mf) > 0 {
        // m[k] on a Map / IntMap is map_get(m, k): an optional
        base.pre = true
        let get_args = [Arg(name: "", value: base, pos: base.pos), Arg(name: "", value: idx, pos: idx.pos)]
        let get_callee = mk_expr(ExprKind.Ident(mf), e.pos)
        e.kind = ExprKind.Call(get_callee, get_args)
        e.internal = true
        return call_expr(c, e, get_callee, get_args, want)
      }
      let _ = try val(c, idx, some(Type.Int), false)
      let k = tk(bt)
      if k == K_ERR { return ok(Type.Err) }
      if k == K_STR { return ok(Type.Int) }
      if k == K_ARRAY { return ok(inner_of(bt)) }
      return fail(c.diags, "E0303", "cannot index a value of type " + tstr(bt), e.pos, "arrays [T], Str (byte access), Map and IntMap can be indexed")
    }
    ExprKind.ArrayLit(elems) {
      if len(elems) == 0 {
        if wk(want) != K_ARRAY {
          return fail(c.diags, "E0304", "cannot infer the element type of an empty array", e.pos, "add a type annotation, e.g. `let xs: [Int] = []`")
        }
        return ok(unwrap(want))
      }
      var et = want_inner(want, K_ARRAY)
      for el in elems {
        let t = try val(c, el, et, false)
        match et {
          none { et = some(t) }
          some(known) {
            if tk(known) == K_NEVER { et = some(t) }
          }
        }
      }
      return ok(Type.Array(unwrap(et)))
    }
    ExprKind.Repeat(value, count) {
      let et = try val(c, value, want_inner(want, K_ARRAY), false)
      let _ = try val(c, count, some(Type.Int), false)
      return ok(Type.Array(widen_fn(et, want_inner(want, K_ARRAY))))
    }
    ExprKind.Unary(op, inner) {
      if op == "!" {
        let _ = try val(c, inner, some(Type.Bool), false)
        return ok(Type.Bool)
      }
      let t = try val(c, inner, none, false)
      let k = tk(t)
      if k != K_INT && k != K_FLOAT && k != K_ERR {
        return fail(c.diags, "E0303", "unary '-' requires Int or Float, found " + tstr(t), e.pos, "")
      }
      return ok(t)
    }
    ExprKind.Binary(op, l, r) { return binary_expr(c, e, op, l, r, want) }
    ExprKind.Call(callee, call_args) { return call_expr(c, e, callee, call_args, want) }
    ExprKind.Lambda(decl) { return lambda_expr(c, e, decl) }
    ExprKind.Try(inner) {
      var rw: Type? = none
      match want {
        some(w) { rw = some(Type.Res(w)) }
        none { }
      }
      let t = try val(c, inner, rw, false)
      let k = tk(t)
      if k == K_ERR { return ok(Type.Err) }
      if k != K_RES {
        var hint = ""
        if k == K_OPT { hint = "for optionals use `x ?? default`, unwrap(x) or `match`" }
        return fail(c.diags, "E0303", "'try' requires a result (T!), found " + tstr(t), e.pos, hint)
      }
      if tk(c.cur.ret) != K_RES && !c.cur.prelude && (c.cur.name == "main" || c.cur.name == "ink_program_main") {
        // `try` in main: on an error print "error: <text>" to standard error and end with status 1
        inner.pre = true
        let stop_args = [Arg(name: "", value: inner, pos: inner.pos)]
        let stop_callee = mk_expr(ExprKind.Ident("__main_try"), e.pos)
        e.kind = ExprKind.Call(stop_callee, stop_args)
        e.internal = true
        return call_expr(c, e, stop_callee, stop_args, want)
      }
      if tk(c.cur.ret) != K_RES {
        var suggested = "Bool"
        if tk(c.cur.ret) != K_UNIT { suggested = tstr(c.cur.ret) }
        var try_hint = "change the return type of '" + c.cur.name + "' to '" + suggested + "!', or handle the error here with `match`"
        if c.cur.name == "main" {
          try_hint = "`main` cannot return a result: handle the error here with `match x { ok(v) { ... } err(e) { ... } }`, or use `unwrap(x)` to stop the program on an error"
        }
        return fail(c.diags, "E0316", "'try' can only be used in a function that returns a result type", e.pos, try_hint)
      }
      return ok(inner_of(t))
    }
  }
}

fn ident_expr(c: Checker, e: Expr, name: Str) -> Type! {
  match try lookup(c, name, e.pos) {
    some(l) {
      if l.defining {
        return fail(c.diags, "E0200", "'" + name + "' is used before the match gives it a value", e.pos,
          "an arm of `let " + name + " = match ...` cannot read " + name + " itself")
      }
      e.sym = SYM_LOCAL
      e.num = l.id
      return ok(l.ty)
    }
    none { }
  }
  match map_get(c.consts, name) {
    some(k) {
      e.sym = SYM_CONST
      e.ref = name
      return ok(k.ty)
    }
    none { }
  }
  if (name == "thread_start" || name == "__std_thread_start") && map_has(c.fns, name) && unwrap(map_get(c.fns, name)).prelude {
    // a call by value would not ask for the effects of the function the thread runs
    return fail(c.diags, "E0302", "'thread_start' cannot be used as a value", e.pos, "call it directly: thread_start(fn() uses io { ... })")
  }
  if generic_kind(c, name) == G_FN {
    return fail(c.diags, "E0318", "generic function '" + name + "' cannot be used as a value", e.pos,
      "wrap it in an anonymous function that has the concrete parameter types and calls it, for example fn(a: Int, b: Int) -> Bool { return " + name + "(a, b) }")
  }
  var is_fn = false
  match map_get(c.fns, name) {
    some(fv) {
      is_fn = true
      if name != "main" && !(starts_with(name, "__") && !c.cur.prelude) {
        // a named function used as a value
        if is_test_name(name) || name == "ink_program_main" { add_unique(c.used_tests, name) }
        e.sym = SYM_FN
        e.ref = name
        add_unique(c.cur.calls, name)
        return ok(fn_value_type(fv))
      }
    }
    none { }
  }
  if is_fn || is_poly(name) || is_float_fn(name) {
    return fail(c.diags, "E0302", "built-in function '" + name + "' cannot be used as a value", e.pos, "wrap it: fn(x: T) -> U { return " + name + "(x) }")
  }
  match map_get(c.enums, name) {
    some(en) {
      return fail(c.diags, "E0302", "'" + name + "' is an enum type, not a value", e.pos, "write " + name + "." + first_variant(variant_names(en)))
    }
    none { }
  }
  if map_has(c.structs, name) || is_type_name(name) { return fail(c.diags, "E0302", "'" + name + "' is a type, not a value", e.pos, "") }
  let names: [Str] = []
  for sc in c.scopes {
    for k in map_keys(sc) { push(names, k) }
  }
  for k in map_keys(c.consts) { push(names, k) }
  let sug = closest(name, names)
  var hint = "declare it first with `let` or `var`"
  if len(sug) > 0 { hint = "did you mean '" + sug + "'?" }
  if len(module_owner(c, name)) > 0 {
    hint = "it is declared in a module: write " + module_owner(c, name)
  } else if name == "null" || name == "nil" || name == "None" || name == "NULL" || name == "nullptr" || name == "undefined" {
    hint = "there is no null: a missing value is `none`, of a type `T?`"
  } else if name == "True" || name == "False" {
    hint = "booleans are written `true` and `false`"
  } else {
    for en_name in map_keys(c.enums) {
      if contains(variant_names(unwrap(map_get(c.enums, en_name))), name) && find(en_name, "<", 0) < 0 {
        return fail(c.diags, "E0200", "undefined name '" + name + "' ('" + name + "' is a variant of enum " + en_name + ")", e.pos,
          "variants are always qualified: write " + en_name + "." + name)
      }
    }
  }
  return fail(c.diags, "E0200", "undefined name '" + name + "'", e.pos, hint)
}

fn field_expr(c: Checker, e: Expr, base: Expr, name: Str, want: Type?) -> Type! {
  let bname = ident_name(base)
  if len(bname) > 0 && !visible(c, bname) {
    if generic_kind(c, bname) == G_ENUM {
      match unwrap(map_get(c.generics, bname)) {
        Item.Enum(g) {
          let no_args: [Arg] = []
          return generic_variant(c, e, false, no_args, g, name, want, e.pos)
        }
        _ { }
      }
    }
    match map_get(c.enums, bname) {
      some(en) {
        let tag = variant_index(en, name)
        if tag < 0 { return unknown_variant(c, en.name, variant_names(en), name, e.pos) }
        if len(en.variants[tag].fields) > 0 {
          return fail(c.diags, "E0301", "variant '" + en.name + "." + name + "' has a payload and must be constructed with arguments", e.pos,
            "write " + en.name + "." + name + "(" + tstr_list(en.variants[tag].fields) + ")")
        }
        e.ck = CK_VARIANT
        e.ref = en.name
        e.num = tag
        return ok(Type.Enum(en.name))
      }
      none { }
    }
  }
  let bt = try val(c, base, none, false)
  let k = tk(bt)
  if k == K_ERR { return ok(Type.Err) }
  if k != K_STRUCT {
    var hint = ""
    if (k == K_ARRAY || k == K_STR) && (name == "len" || name == "length" || name == "size") {
      hint = "use the built-in function len(x)"
    } else if k == K_OPT {
      hint = "this is an optional; unwrap it first with `match`, `??` or unwrap(x)"
    }
    return fail(c.diags, "E0204", "type " + tstr(bt) + " has no fields", e.pos, hint)
  }
  let st = unwrap(map_get(c.structs, name_of(bt)))
  if st.prelude && !c.cur.prelude && !is_record(st.name) {
    return fail(c.diags, "E0204", "the fields of built-in type " + st.name + " are private", e.pos,
      "use the built-in functions for this type (map_get, map_len, imap_get, ...; for a ProcResult its fields .status .out .err)")
  }
  var idx = -1
  let fnames: [Str] = []
  for i in 0..len(st.fields) {
    push(fnames, st.fields[i].name)
    if st.fields[i].name == name { idx = i }
  }
  if idx < 0 {
    let sug = closest(name, fnames)
    var hint = "fields: " + join(fnames, ", ")
    if len(sug) > 0 { hint = "did you mean '" + sug + "'?" }
    if len(tuple_shown(st.name)) > 0 {
      var part = name
      if starts_with(name, "_") { part = substr(name, 1, len(name)) }
      if !starts_with(name, "_") {
        return fail(c.diags, "E0204", "the tuple " + tuple_shown(st.name) + " has no field '" + name + "'", e.pos, "its parts are numbered from 0: `t.0`, `t.1`, ...")
      }
      return fail(c.diags, "E0204", "the tuple " + tuple_shown(st.name) + " has no part '" + part + "'", e.pos,
        "its parts are numbered from 0: `t.0`, `t.1`, ...")
    }
    return fail(c.diags, "E0204", "struct '" + st.name + "' has no field '" + name + "'", e.pos, hint)
  }
  e.ck = CK_FIELD
  e.ref = st.name
  e.num = idx
  return ok(st.fields[idx].ty)
}

// The standard function `map_<what>` / `imap_<what>` for a value of type Map<V> / IntMap<V>
// ("" for any other type). A program that defines its own function of that name has the
// standard one under `__std_...`.
fn map_fn(c: Checker, t: Type, what: Str) -> Str {
  var f = ""
  if std_type_is(c, t, "Map") { f = "map_" + what }
  if std_type_is(c, t, "IntMap") { f = "imap_" + what }
  if len(f) == 0 { return "" }
  if map_has(c.generics, "__std_" + f) || map_has(c.fns, "__std_" + f) { return "__std_" + f }
  return f
}

// The standard tuple struct of n parts ("Tuple2", or "__std_Tuple2" when the program has its own).
fn std_tuple(c: Checker, n: Str) -> Str {
  if map_has(c.generics, "__std_Tuple" + n) { return "__std_Tuple" + n }
  return "Tuple" + n
}

// Is t an instance of the standard generic type `base` (Map, IntMap)? A program that
// defines a type of that name has the standard one under `__std_<base>`.
fn std_type_is(c: Checker, t: Type, base: Str) -> Bool {
  let n = tstr(t)
  if map_has(c.generics, "__std_" + base) { return starts_with(n, "__std_" + base + "<") }
  return starts_with(n, base + "<")
}

// The parser writes `for a, b in X { body }` as a block of a hidden counter and
// `for b in X { counter += 1  let a = counter  body }` (index and element of an
// array). When X turns out to be a Map / IntMap the block is rewritten here to go
// over keys and values: `let t = X`, then for each key k of map_keys(t) (the keys
// as they were when the loop began) `match map_get(t, k) { some(b) { let a = k  body } _ { } }`,
// so a key that the body has removed in the meantime is skipped.
fn pair_loop_over_map(c: Checker, block: [Stmt]) -> Bool! {
  if len(block) != 2 || block[1].ename != "pair" { return ok(false) }
  match block[1].kind {
    StmtKind.ForIn(value, iter, body) {
      var key = ""
      if len(body) < 2 { return ok(false) }
      match body[1].kind {
        StmtKind.Let(_, name, _, _) { key = name }
        _ { return ok(false) }
      }
      let it = try val(c, iter, none, false)
      iter.pre = true
      let keys_fn = map_fn(c, it, "keys")
      if len(keys_fn) == 0 { return ok(false) }
      let get_fn = map_fn(c, it, "get")
      let at = iter.pos
      // names no program can write
      let tmp = "for@" + Str(at.line) + ":" + Str(at.col)
      let hidden_key = "key@" + Str(at.line) + ":" + Str(at.col)
      let get_call = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident(get_fn), at), [
        Arg(name: "", value: mk_expr(ExprKind.Ident(tmp), at), pos: at),
        Arg(name: "", value: mk_expr(ExprKind.Ident(hidden_key), at), pos: at),
      ]), at)
      let inner: [Stmt] = []
      if key != "_" { push(inner, mk_stmt(StmtKind.Let(false, key, none, mk_expr(ExprKind.Ident(hidden_key), at)), at)) }
      for k in 2..len(body) { push(inner, body[k]) } // body[0] and body[1] are the counter of the array form
      let some_locals: [Int] = []
      let other_locals: [Int] = []
      let gone: [Stmt] = []
      let arms = [Arm(pat: Pattern.SomeP(value, at), body: inner, tag: -1, locals: some_locals), Arm(pat: Pattern.Wild(at), body: gone, tag: -1, locals: other_locals)]
      let keys_call = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident(keys_fn), at), [Arg(name: "", value: mk_expr(ExprKind.Ident(tmp), at), pos: at)]), at)
      keys_call.internal = true
      get_call.internal = true
      block[0] = mk_stmt(StmtKind.Let(false, tmp, none, iter), at)
      block[1] = mk_stmt(StmtKind.ForIn(hidden_key, keys_call, [mk_stmt(StmtKind.Match(get_call, arms), at)]), at)
      return ok(true)
    }
    _ { }
  }
  return ok(false)
}

// The name of the standard function that `e` calls, if that function has no effect
// and does not change its arguments ("" otherwise): its only use is its value.
fn pure_std_call(c: Checker, e: Expr) -> Str {
  match e.kind {
    ExprKind.Call(callee, _) {
      var name = ""
      match callee.kind {
        ExprKind.Ident(n) { name = n }
        _ { return "" }
      }
      // implemented by the compiler: no effect and nothing changed
      if name == "len" || name == "sqrt" || name == "floor" || name == "ceil" { return name }
      if name == "__map_of" || name == "__imap_of" { return "a map literal" }
      if e.ck == CK_CONV || e.ck == CK_STRUCT || e.ck == CK_VARIANT { return name }
      if e.ck != CK_FN { return "" }
      match map_get(c.fns, e.ref) {
        some(f) {
          if !f.prelude || len(f.effects) > 0 { return "" }
          var plain = f.decl.name
          if starts_with(plain, "__std_") { plain = substr(plain, 6, len(plain)) }
          // map / filter / fold ...: the function given may change something; a comparison
          // given to sorted_by has no business doing so, and the copy is the only result
          // taking a value from a channel waits for it, also when the value is not used
          if plain == "chan_recv" || plain == "chan_recv_for" || plain == "chan_recv_any" || plain == "chan_recv_any_for" { return "" }
          if plain != "sorted_by" {
            for p in f.params {
              if tk(p.ty) == K_FN { return "" }
            }
          }
          if e.internal && (plain == "map_get" || plain == "imap_get") { return "m[k]" }
          if starts_with(plain, "__") { return "" }
          // these return a value and also change their first argument
          if plain == "map_remove" || plain == "imap_remove" || plain == "remove_at" || plain == "rng_next" || plain == "rng_below" || plain == "rng_float" { return "" }
          return plain
        }
        none { return "" }
      }
    }
    _ { return "" }
  }
}

// Is e a call of the standard function `name`?
fn same_std_call(e: Expr, name: Str) -> Bool {
  match e.kind {
    ExprKind.Call(callee, _) {
      match callee.kind {
        ExprKind.Ident(n) { return n == name }
        _ { return false }
      }
    }
    _ { return false }
  }
}

fn is_comparison(op: Str) -> Bool { return op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" }

fn binary_expr(c: Checker, e: Expr, op: Str, l: Expr, r: Expr, want: Type?) -> Type! {
  if op == "&&" || op == "||" {
    let _ = try val(c, l, some(Type.Bool), false)
    let _ = try val(c, r, some(Type.Bool), false)
    return ok(Type.Bool)
  }
  if op == "?:" {
    let _ = try val(c, l, some(Type.Bool), false)
    e.oty = Type.Bool
    match r.kind {
      ExprKind.Binary(_, a, b) {
        // the first branch gives the type unless it never returns (`c ? panic("...") : v`)
        let at = try val(c, a, want, true)
        var bw = want
        if tk(at) != K_NEVER && tk(at) != K_ERR { bw = some(at) }
        let bt = try val(c, b, bw, true)
        var rt = at
        if tk(at) == K_NEVER { rt = bt }
        r.ty = rt
        r.oty = Type.Bool
        return ok(rt)
      }
      _ { }
    }
    return ok(Type.Err)
  }
  if op == "??" {
    var lw: Type? = none
    match want {
      some(w) {
        // T?? does not exist: an optional result gives the left side no expected type
        if tk(w) != K_OPT { lw = some(Type.Opt(w)) }
      }
      none { }
    }
    // not `val`: a left side that is no optional gets the message about `??`, not a type mismatch
    let ot = try expr(c, l, lw)
    if tk(ot) == K_ERR {
      let _ = try val(c, r, none, false)
      return ok(Type.Err)
    }
    if tk(ot) == K_RES && tk(inner_of(ot)) == K_OPT {
      return fail(c.diags, "E0303", "'??' cannot be used on a result that holds an optional (" + tstr(ot) + ")", l.pos,
        "use `unwrap_or(x, default)`, or handle both cases with `match x { ok(v) { ... } err(e) { ... } }`")
    }
    if tk(ot) == K_RES && !same_std_call(l, "__res_opt") {
      // `result ?? default`: the value, or the default if it is an error. The left side
      // becomes an optional (`__res_opt(result)`), so the right side stays lazy.
      l.pre = true
      let opt_callee = mk_expr(ExprKind.Ident("__res_opt"), l.pos)
      let as_opt = mk_expr(ExprKind.Call(opt_callee, [Arg(name: "", value: l, pos: l.pos)]), l.pos)
      as_opt.internal = true
      e.kind = ExprKind.Binary("??", as_opt, r)
      return binary_expr(c, e, "??", as_opt, r, want)
    }
    if tk(ot) != K_OPT {
      var q_hint = ""
      if tk(ot) == K_RES { q_hint = "`??` is for optionals (T?); for a result (T!) use `try x`, `unwrap(x)` or `match x { ok(v) { ... } err(e) { ... } }`" }
      return fail(c.diags, "E0303", "left side of '??' must be an optional, found " + tstr(ot), l.pos, q_hint)
    }
    let _ = try val(c, r, some(inner_of(ot)), true)
    return ok(inner_of(ot))
  }
  let lt = try val(c, l, none, false)
  let lk = tk(lt)
  if lk == K_OPT && (op == "==" || op == "!=") {
    // T? is compared with T?, with a plain T and with `none`, for the types `==` knows
    let it = inner_of(lt)
    let ik = tk(it)
    var comparable = ik == K_INT || ik == K_FLOAT || ik == K_BOOL || ik == K_STR
    if ik == K_ENUM && unwrap(map_get(c.enums, name_of(it))).plain { comparable = true }
    if !comparable {
      return fail(c.diags, "E0303", "operator '" + op + "' is not defined for " + tstr(lt), e.pos,
        "`==` compares optionals of Int, Float, Bool, Str and payload-free enums; for this type ask `is_some(x)` / `is_none(x)` or read the value with `match x { some(v) { ... } none { ... } }`")
    }
    let rt = try expr(c, r, some(lt))
    if tk(rt) == K_ERR { return ok(Type.Bool) }
    if !assignable(rt, lt) && !assignable(rt, it) { return mismatch(c, lt, rt, r.pos) }
    if ik == K_STR { add_unique(c.cur.calls, "__str_eq") }
    e.oty = lt
    return ok(Type.Bool)
  }
  if lk == K_OPT && op != "==" && op != "!=" {
    return fail(c.diags, "E0303", "operator '" + op + "' cannot be applied to " + tstr(lt) + ": the left operand is an optional", l.pos,
      "unwrap it first with `x ?? default`, `unwrap(x)` or a `match`")
  }
  if lk == K_RES {
    var res_hint = "use `(try x)` to pass the error on to the caller, or handle both cases with `match x { ok(v) { ... } err(e) { ... } }`"
    if tk(c.cur.ret) != K_RES {
      res_hint = "handle both cases with `match x { ok(v) { ... } err(e) { ... } }`, or use `unwrap(x)` to stop the program on an error (`try` needs a function that returns a result)"
    }
    return fail(c.diags, "E0303", "operator '" + op + "' cannot be applied to " + tstr(lt) + ": the left operand is a result", l.pos, res_hint)
  }
  var rw: Type? = some(lt)
  if lk == K_ERR || lk == K_NEVER { rw = none }
  let rt = try val(c, r, rw, false)
  if lk == K_ERR || tk(rt) == K_ERR {
    if is_comparison(op) { return ok(Type.Bool) }
    return ok(Type.Err)
  }
  e.oty = lt
  let undefined = "operator '" + op + "' is not defined for " + tstr(lt)
  if op == "+" {
    if lk == K_INT || lk == K_FLOAT || lk == K_STR {
      if lk == K_STR { add_unique(c.cur.calls, "__str_concat") }
      return ok(lt)
    }
    if lk == K_ARRAY {
      return fail(c.diags, "E0303", undefined, e.pos, "add one element with `push(xs, v)` (it changes xs); join two arrays into a new one with `concat(a, b)`")
    }
    return fail(c.diags, "E0303", undefined, e.pos, "'+' works on Int, Float and Str")
  }
  if op == "-" || op == "*" || op == "/" {
    if lk == K_INT || lk == K_FLOAT { return ok(lt) }
    return fail(c.diags, "E0303", undefined, e.pos, "'" + op + "' works on Int and Float")
  }
  if op == "==" || op == "!=" {
    if lk == K_STR { add_unique(c.cur.calls, "__str_eq") }
    if lk == K_INT || lk == K_FLOAT || lk == K_BOOL || lk == K_STR { return ok(Type.Bool) }
    if lk == K_ENUM && unwrap(map_get(c.enums, name_of(lt))).plain { return ok(Type.Bool) }
    var hint = "'==' works on Int, Float, Bool, Str and payload-free enums; compare arrays element by element (lengths first), struct fields one by one, enums with `match`"
    if lk == K_OPT { hint = "optionals cannot be compared directly: give a default first (`x ?? default == value`), ask `is_some(x)` / `is_none(x)`, or read the value with `match x { some(v) { ... } none { ... } }`" }
    return fail(c.diags, "E0303", undefined, e.pos, hint)
  }
  if is_comparison(op) {
    if lk == K_INT || lk == K_FLOAT { return ok(Type.Bool) }
    if lk == K_STR {
      // byte order, as compare(a, b)
      add_unique(c.cur.calls, "__str_cmp")
      return ok(Type.Bool)
    }
    return fail(c.diags, "E0303", undefined, e.pos, "'" + op + "' works on Int, Float and Str")
  }
  // % +% -% *% & | ^ << >>
  if lk == K_INT { return ok(lt) }
  return fail(c.diags, "E0303", undefined, e.pos, "'" + op + "' works on Int only")
}

// ---- calls ------------------------------------------------------------------

fn positional(c: Checker, call_args: [Arg], what: Str) -> Bool! {
  for a in call_args {
    if len(a.name) > 0 {
      return fail(c.diags, "E0315", "named arguments are only used for struct construction; " + what + " takes positional arguments", a.pos, "")
    }
  }
  return ok(true)
}

fn arg_count(c: Checker, call_args: [Arg], pos: Pos, n: Int, sig: Str) -> Bool! {
  if len(call_args) == n { return ok(true) }
  var hint = ""
  if len(sig) > 0 { hint = "signature: " + sig }
  return fail(c.diags, "E0301", "wrong number of arguments: expected " + Str(n) + ", found " + Str(len(call_args)), pos, hint)
}

fn needs_context(v: Expr) -> Bool {
  match v.kind {
    ExprKind.NoneLit { return true }
    ExprKind.ArrayLit(elems) { return len(elems) == 0 }
    ExprKind.Call(callee, _) { return ident_name(callee) == "err" }
    _ { return false }
  }
}

// Checks arguments against generic parameter type syntax, inferring type
// parameters from the arguments (and from the expected type, bound beforehand).
fn infer_args(c: Checker, call_args: [Arg], pos: Pos, gname: Str, tps: [Str], nodes: [TypeNode], env: TEnv) -> [Type]! {
  let later: [Int] = []
  for i in 0..len(call_args) {
    let v = call_args[i].value
    if !unbound(nodes[i], env, tps) {
      let pt = try resolve_in(c, env, nodes[i])
      let _ = try val(c, v, some(pt), false)
      continue
    }
    if needs_context(v) {
      push(later, i)
      continue
    }
    let at = try val(c, v, none, false)
    unify(c, nodes[i], at, env, tps)
  }
  var unknown_arg = false
  for a in call_args {
    if has_err(a.value.ty) { unknown_arg = true }
  }
  for tp in tps {
    // With unknown types around (an earlier error, or an uncalled generic body) stay quiet.
    if !env_has(env, tp) && (c.lenient || unknown_arg) { env_set(env, tp, Type.Err) }
    if !env_has(env, tp) && (ends_with(gname, "map_new") && len(call_args) == 0) {
      return fail(c.diags, "E0318", "cannot tell what this empty map holds", pos, "say the type where it is used: `let m: Map<Int> = {}` (an IntMap<V> for whole-number keys)")
    }
    if !env_has(env, tp) {
      return fail(c.diags, "E0318", "cannot infer type parameter '" + tp + "' of '" + gname + "'", pos,
        "the argument types (or the expected result type) must determine every type parameter; add a type annotation such as `let x: Type = ...`")
    }
  }
  for i in later {
    let pt = try resolve_in(c, env, nodes[i])
    let _ = try val(c, call_args[i].value, some(pt), false)
  }
  let targs: [Type] = []
  for tp in tps { push(targs, unwrap(tenv_get(env, tp))) }
  // arguments checked before their parameter type was known must still match
  for i in 0..len(call_args) {
    let pt = try resolve_in(c, env, nodes[i])
    let v = call_args[i].value
    if !assignable(v.ty, pt) { return mismatch(c, pt, v.ty, v.pos) }
  }
  return ok(targs)
}

// A variant of a generic enum: `Tree.Leaf` (has_args false) or `Tree.Node(...)`.
fn generic_variant(c: Checker, e: Expr, has_args: Bool, call_args: [Arg], g: EnumDecl, vname: Str, want: Type?, pos: Pos) -> Type! {
  var tag = -1
  let vnames: [Str] = []
  for i in 0..len(g.variants) {
    push(vnames, g.variants[i].name)
    if g.variants[i].name == vname { tag = i }
  }
  if tag < 0 { return unknown_variant(c, g.name, vnames, vname, pos) }
  let v = g.variants[tag]
  let env = no_env()
  bind_from_want(c, g.name, g.tparams, want, env)
  var targs = empty_types()
  if !has_args {
    if len(v.fields) > 0 {
      return fail(c.diags, "E0301", "variant '" + g.name + "." + v.name + "' has a payload and must be constructed with arguments", pos, "")
    }
    for tp in g.tparams {
      match tenv_get(env, tp) {
        some(t) { push(targs, t) }
        none {
          return fail(c.diags, "E0318", "cannot infer type parameter '" + tp + "' of '" + g.name + "' for '" + g.name + "." + v.name + "'", pos,
            "add a type annotation, e.g. `let x: " + g.name + "<...> = " + g.name + "." + v.name + "`")
        }
      }
    }
  } else {
    let _ = try positional(c, call_args, "an enum variant")
    if len(v.fields) == 0 {
      return fail(c.diags, "E0301", "variant '" + g.name + "." + v.name + "' has no payload", pos, "write " + g.name + "." + v.name + " without parentheses")
    }
    let _ = try arg_count(c, call_args, e.pos, len(v.fields), "")
    targs = try infer_args(c, call_args, e.pos, g.name, g.tparams, v.fields, env)
  }
  let ty = try inst_type(c, Item.Enum(g), targs)
  e.ck = CK_VARIANT
  e.ref = name_of(ty)
  e.num = tag
  return ok(ty)
}

fn call_value(c: Checker, e: Expr, call_args: [Arg], ft: FnType) -> Type! {
  let _ = try positional(c, call_args, "a function value")
  let _ = try arg_count(c, call_args, e.pos, len(ft.params), tstr(Type.Fn(ft)))
  for i in 0..len(call_args) { let _ = try val(c, call_args[i].value, some(ft.params[i]), false) }
  let _ = try need_effects(c, ft.effects, e.pos, "this function value")
  e.ck = CK_CLOSURE
  return ok(ft.ret)
}

fn struct_sig(name: Str, st: StructInfo) -> Str {
  let parts: [Str] = []
  for f in st.fields { push(parts, f.name + ": " + tstr(f.ty)) }
  return name + "(" + join(parts, ", ") + ")"
}

fn fn_sig(name: Str, f: FnInfo) -> Str {
  let parts: [Str] = []
  for p in f.params { push(parts, p.name + ": " + tstr(p.ty)) }
  var s = "fn " + name + "(" + join(parts, ", ") + ")"
  if tk(f.ret) != K_UNIT { s = s + " -> " + tstr(f.ret) }
  return s
}

fn call_expr(c: Checker, e: Expr, callee: Expr, call_args: [Arg], want: Type?) -> Type! {
  if e.internal { callee.internal = true }
  canon(c, callee)
  var name = ident_name(callee)
  if starts_with(name, "tuple@") && e.internal {
    let std = std_tuple(c, substr(name, 6, len(name)))
    callee.kind = ExprKind.Ident(std)
    name = std
  }
  if name == "__map_empty" && e.internal {
    // `{}`: an empty IntMap where one is expected, otherwise an empty Map
    var maker = "map_new"
    match want {
      some(w) {
        if std_type_is(c, w, "IntMap") { maker = "imap_new" }
      }
      none { }
    }
    if map_has(c.generics, "__std_" + maker) { maker = "__std_" + maker }
    callee.kind = ExprKind.Ident(maker)
    name = maker
  }
  // a call the compiler wrote (`m[k]` is map_get, ...) means the standard function, not a
  // local variable or parameter of that name
  if len(name) > 0 && !e.internal {
    // a local variable holding a function takes precedence over a global function
    match try lookup(c, name, callee.pos) {
      some(lv) {
        if tk(lv.ty) == K_FN {
          let _ = try expr(c, callee, none)
          return call_value(c, e, call_args, fn_of(lv.ty))
        }
        if tk(lv.ty) == K_ERR {
          // a value whose type is not known (e.g. of a type parameter while a generic is
          // checked without type arguments): checked for real in each instance
          let _ = try expr(c, callee, none)
          for a in call_args { let _ = try val(c, a.value, none, true) }
          return ok(Type.Err)
        }
      }
      none { }
    }
    // any other local of that name is not in the way: functions have their own
    // namespace, and inside a module the module's own function comes first (not for a
    // call the compiler wrote: that one means the standard function)
    var q = name
    if !e.internal { q = qualify(c, name, callee.pos.file) }
    if q != name {
      callee.kind = ExprKind.Ident(q)
      name = q
    }
  }
  match callee.kind {
    ExprKind.Field(base, vname) {
      let bname = ident_name(base)
      if len(bname) > 0 && !visible(c, bname) {
        if generic_kind(c, bname) == G_ENUM {
          match unwrap(map_get(c.generics, bname)) {
            Item.Enum(g) { return generic_variant(c, e, true, call_args, g, vname, want, callee.pos) }
            _ { }
          }
        }
        match map_get(c.enums, bname) {
          some(en) {
            let tag = variant_index(en, vname)
            if tag < 0 { return unknown_variant(c, en.name, variant_names(en), vname, callee.pos) }
            let v = en.variants[tag]
            let _ = try positional(c, call_args, "an enum variant")
            if len(v.fields) == 0 {
              return fail(c.diags, "E0301", "variant '" + en.name + "." + v.name + "' has no payload", e.pos, "write " + en.name + "." + v.name + " without parentheses")
            }
            let _ = try arg_count(c, call_args, e.pos, len(v.fields), en.name + "." + v.name + "(" + tstr_list(v.fields) + ")")
            for i in 0..len(call_args) { let _ = try val(c, call_args[i].value, some(v.fields[i]), false) }
            e.ck = CK_VARIANT
            e.ref = en.name
            e.num = tag
            return ok(Type.Enum(en.name))
          }
          none { }
        }
      }
    }
    _ { }
  }
  match callee.kind {
    ExprKind.Field(base, fname) {
      let bt = try val(c, base, none, false)
      if tk(bt) == K_ERR {
        for a in call_args { let _ = try val(c, a.value, none, false) }
        return ok(Type.Err)
      }
      if tk(bt) == K_STRUCT {
        let st = unwrap(map_get(c.structs, name_of(bt)))
        if !(st.prelude && !c.cur.prelude) || is_record(st.name) || len(tuple_shown(st.name)) > 0 {
          for i in 0..len(st.fields) {
            if st.fields[i].name == fname {
              // a struct field holding a function
              let fty = st.fields[i].ty
              callee.ck = CK_FIELD
              callee.ref = st.name
              callee.num = i
              callee.ty = fty
              if tk(fty) == K_FN { return call_value(c, e, call_args, fn_of(fty)) }
              return fail(c.diags, "E0302", "a value of type " + tstr(fty) + " is not callable", e.pos,
                "'" + fname + "' is a field of struct " + st.name + ", not a function")
            }
          }
        }
      }
      // method call syntax: x.f(a, b) means f(x, a, b)
      base.pre = true
      let new_args = [Arg(name: "", value: base, pos: base.pos)]
      for a in call_args { push(new_args, a) }
      let new_callee = mk_expr(ExprKind.Ident(fname), callee.pos)
      e.kind = ExprKind.Call(new_callee, new_args)
      return call_expr(c, e, new_callee, new_args, want)
    }
    _ { }
  }
  if len(name) == 0 {
    let ct = try val(c, callee, none, false)
    if tk(ct) == K_ERR {
      for a in call_args { let _ = try val(c, a.value, none, false) }
      return ok(Type.Err)
    }
    if tk(ct) == K_FN { return call_value(c, e, call_args, fn_of(ct)) }
    return fail(c.diags, "E0302", "a value of type " + tstr(ct) + " is not callable", e.pos, "only named functions can be called")
  }
  if is_type_name(name) { return conversion(c, e, name, call_args) }
  if generic_kind(c, name) != G_NONE { return generic_call(c, e, name, call_args, want) }
  match map_get(c.structs, name) {
    some(st) {
      if st.prelude && !c.cur.prelude && !is_record(name) {
        var hint = ""
        if name == "NetConn" { hint = "connections are opened with net_connect(host, port, timeout_ms)" }
        if name == "Library" { hint = "libraries are loaded with ffi_open(name)" }
        if name == "Device" { hint = "devices are opened with dev_open(name)" }
        if name == "ProcResult" { hint = "it is the result of proc_run(program, args, input, timeout_ms)" }
        return fail(c.diags, "E0206", "built-in type '" + name + "' cannot be constructed directly", e.pos, hint)
      }
      let sig = struct_sig(name, st)
      let _ = try arg_count(c, call_args, e.pos, len(st.fields), sig)
      for i in 0..len(call_args) {
        let a = call_args[i]
        let f = st.fields[i]
        if a.name != f.name {
          return fail(c.diags, "E0315", "struct fields must be given by name, in declaration order: expected '" + f.name + ":' here", a.pos, "write " + sig)
        }
        let _ = try val(c, a.value, some(f.ty), false)
      }
      e.ck = CK_STRUCT
      e.ref = name
      return ok(Type.Struct(name))
    }
    none { }
  }
  match map_get(c.enums, name) {
    some(en) {
      return fail(c.diags, "E0302", "'" + name + "' is an enum; construct a variant instead", e.pos, "write " + name + "." + first_variant(variant_names(en)) + "(...)")
    }
    none { }
  }
  if is_poly(name) { return builtin_call(c, e, name, call_args, want) }
  if is_float_fn(name) {
    let _ = try positional(c, call_args, "'" + name + "'")
    let _ = try arg_count(c, call_args, e.pos, 1, name + "(x: Float) -> Float")
    let _ = try val(c, call_args[0].value, some(Type.Float), false)
    e.ck = CK_BUILTIN
    e.ref = name
    return ok(Type.Float)
  }
  match intr_sig(name) {
    some(sig) {
      if !c.cur.prelude { return fail(c.diags, "E0206", "'" + name + "' is a compiler intrinsic and cannot be used in user code", e.pos, "") }
      let _ = try arg_count(c, call_args, e.pos, len(sig.params), "")
      for i in 0..len(call_args) { let _ = try val(c, call_args[i].value, some(sig.params[i]), false) }
      if len(sig.effect) > 0 { let _ = try need_effect(c, sig.effect, e.pos, name) }
      add_unique(c.cur.intr, name)
      e.ck = CK_INTR
      e.ref = name
      return ok(sig.ret)
    }
    none { }
  }
  var target: FnInfo? = map_get(c.fns, name)
  if starts_with(name, "__") && !c.cur.prelude { target = none }
  match target {
    none {
      let cands: [Str] = []
      for k in map_keys(c.fns) { push(cands, k) }
      for k in ["len", "push", "pop", "unwrap", "panic", "assert", "ok", "err", "exit", "sqrt", "floor", "ceil"] { push(cands, k) }
      for k in map_keys(c.structs) { push(cands, k) }
      let sug = closest(name, cands)
      var hint = ""
      if name == "length" || name == "size" || name == "count" {
        hint = "use the built-in function len(x)"
      } else if len(module_owner(c, name)) > 0 {
        hint = "it is declared in a module: write " + module_owner(c, name)
      } else if name == "reduce" || name == "foldl" {
        hint = "use fold(xs, start, fn(acc: A, x: T) -> A { ... })"
      } else if name == "forEach" || name == "each" {
        hint = "use a loop: `for x in xs { ... }`"
      } else if name == "append" || name == "add" || name == "push_back" {
        hint = "use push(xs, value)"
      } else if name == "println" || name == "printf" || name == "puts" || name == "echo" {
        hint = "use print(text) (it adds the newline; convert numbers with Str(x))"
      } else if name == "str" || name == "string" || name == "toString" || name == "to_string" {
        hint = "use Str(x)"
      } else if name == "int" || name == "parseInt" {
        hint = "use Int(x) for a Float, parse_int(s) for a Str"
      } else if name == "float" || name == "parseFloat" {
        hint = "use Float(x) for an Int, parse_float(s) for a Str"
      } else if len(sug) > 0 {
        hint = "did you mean '" + sug + "'?"
      } else if visible(c, name) {
        hint = "'" + name + "' is a variable that does not hold a function"
      } else {
        hint = "define `fn " + name + "(...)`; there are no methods: `x." + name + "(a)` is another spelling of `" + name + "(x, a)`"
      }
      return fail(c.diags, "E0200", "undefined function '" + name + "'", e.pos, hint)
    }
    some(f) {
      let _ = try positional(c, call_args, "a function call")
      if name == "main" { return fail(c.diags, "E0302", "'main' is the program entry point and cannot be called", e.pos, "") }
      let _ = try arg_count(c, call_args, e.pos, len(f.params), fn_sig(name, f))
      let arg_types: [Type] = []
      for i in 0..len(call_args) { push(arg_types, try val(c, call_args[i].value, some(f.params[i].ty), false)) }
      let _ = try need_effects(c, f.effects, e.pos, name)
      if f.prelude && (f.decl.name == "thread_start" || f.decl.name == "__std_thread_start") && tk(arg_types[0]) == K_FN {
        // the thread runs the function given: whoever starts it needs that function's effects
        let _ = try need_effects(c, fn_of(arg_types[0]).effects, e.pos, name)
      }
      if is_test_name(name) || name == "ink_program_main" { add_unique(c.used_tests, name) }
      add_unique(c.cur.calls, name)
      e.ck = CK_FN
      e.ref = name
      return ok(f.ret)
    }
  }
}

// Conversions are written TypeName(value).
fn conversion(c: Checker, e: Expr, name: Str, call_args: [Arg]) -> Type! {
  let _ = try positional(c, call_args, "a conversion")
  let _ = try arg_count(c, call_args, e.pos, 1, "")
  let at = try val(c, call_args[0].value, none, false)
  e.ck = CK_CONV
  let k = tk(at)
  if k == K_ERR { return ok(Type.Err) }
  var conv = ""
  if k == K_INT && name == "Float" { conv = "i2f" }
  if k == K_FLOAT && name == "Int" { conv = "f2i" }
  if k == K_INT && name == "Str" { conv = "i2s" }
  if k == K_FLOAT && name == "Str" { conv = "f2s" }
  if k == K_BOOL && name == "Str" { conv = "b2s" }
  if len(conv) == 0 {
    var hint = "supported conversions: Float(Int), Int(Float), Str(Int), Str(Float), Str(Bool)"
    if k == K_STR && name == "Int" { hint = "use parse_int(s), which returns Int? (none if the text is not a valid integer)" }
    if tstr(at) == name { hint = "the value is already of type " + name + "; remove the conversion" }
    return fail(c.diags, "E0303", "cannot convert " + tstr(at) + " to " + name, e.pos, hint)
  }
  e.ref = conv
  if conv == "i2s" { add_unique(c.cur.calls, "__int_to_str") }
  if conv == "f2s" { add_unique(c.cur.calls, "__float_to_str") }
  if conv == "b2s" { add_unique(c.cur.calls, "__bool_to_str") }
  if name == "Int" { return ok(Type.Int) }
  if name == "Float" { return ok(Type.Float) }
  return ok(Type.Str)
}

// A call that names a generic declaration: generic function call or generic struct construction.
fn generic_call(c: Checker, e: Expr, name: Str, call_args: [Arg], want: Type?) -> Type! {
  let g = unwrap(map_get(c.generics, name))
  let env = no_env()
  // the parser and the checker write calls of `__` functions (map literals, `try` in main,
  // `result ?? default`, `m[k]` when the program has its own map_get); a program may not
  if starts_with(name, "__") && !c.cur.prelude && !e.internal {
    return fail(c.diags, "E0206", "'" + name + "' is internal to the compiler and cannot be used in user code", e.pos, "")
  }
  match g {
    Item.Enum(d) {
      if d.prelude && !c.cur.prelude { return fail(c.diags, "E0206", "built-in type '" + name + "' cannot be constructed directly", e.pos, "") }
      var first = "Variant"
      if len(d.variants) > 0 { first = d.variants[0].name }
      return fail(c.diags, "E0302", "'" + name + "' is an enum; construct a variant instead", e.pos, "write " + name + "." + first + "(...)")
    }
    Item.Struct(d) {
      if d.prelude && !c.cur.prelude && !is_record(name) {
        var hint = ""
        if name == "Map" { hint = "use map_new()" }
        if name == "IntMap" { hint = "use imap_new()" }
        return fail(c.diags, "E0206", "built-in type '" + name + "' cannot be constructed directly", e.pos, hint)
      }
      let parts: [Str] = []
      let nodes: [TypeNode] = []
      for f in d.fields {
        push(parts, f.name + ": ...")
        push(nodes, f.ty)
      }
      let sig = name + "(" + join(parts, ", ") + ")"
      let _ = try arg_count(c, call_args, e.pos, len(d.fields), sig)
      for i in 0..len(call_args) {
        if call_args[i].name != d.fields[i].name {
          return fail(c.diags, "E0315", "struct fields must be given by name, in declaration order: expected '" + d.fields[i].name + ":' here", call_args[i].pos, "write " + sig)
        }
      }
      bind_from_want(c, d.name, d.tparams, want, env)
      let targs = try infer_args(c, call_args, e.pos, d.name, d.tparams, nodes, env)
      let ty = try inst_type(c, g, targs)
      e.ck = CK_STRUCT
      e.ref = name_of(ty)
      return ok(ty)
    }
    Item.Fn(d) {
      let _ = try positional(c, call_args, "a function call")
      let pnames: [Str] = []
      let nodes: [TypeNode] = []
      for p in d.params {
        push(pnames, p.name)
        push(nodes, p.ty)
      }
      let _ = try arg_count(c, call_args, e.pos, len(d.params), "fn " + name + "<" + join(d.tparams, ", ") + ">(" + join(pnames, ", ") + ")")
      match want {
        some(w) {
          match d.ret {
            some(r) { unify(c, r, w, env, d.tparams) }
            none { }
          }
        }
        none { }
      }
      let targs = try infer_args(c, call_args, e.pos, d.name, d.tparams, nodes, env)
      let f = try inst_fn(c, d, targs, e.pos)
      let _ = try need_effects(c, f.effects, e.pos, name)
      add_unique(c.cur.calls, f.name)
      e.ck = CK_FN
      e.ref = f.name
      return ok(f.ret)
    }
    _ { panic("generic_call: not a generic declaration") }
  }
}

fn builtin_call(c: Checker, e: Expr, name: Str, call_args: [Arg], want: Type?) -> Type! {
  let _ = try positional(c, call_args, "'" + name + "'")
  e.ck = CK_BUILTIN
  e.ref = name
  if name == "len" {
    let _ = try arg_count(c, call_args, e.pos, 1, "len(x: Str | [T]) -> Int")
    let t = try val(c, call_args[0].value, none, false)
    let k = tk(t)
    if k != K_STR && k != K_ARRAY && k != K_ERR {
      var len_hint = ""
      if starts_with(tstr(t), "Map<") { len_hint = "use map_len(m)" }
      return fail(c.diags, "E0303", "len() requires a Str or an array, found " + tstr(t), e.pos, len_hint)
    }
    return ok(Type.Int)
  }
  if name == "push" {
    let _ = try arg_count(c, call_args, e.pos, 2, "push(a: [T], value: T)")
    let t = try val(c, call_args[0].value, none, false)
    if tk(t) == K_ERR {
      let _ = try val(c, call_args[1].value, none, false)
      return ok(Type.Unit)
    }
    if tk(t) != K_ARRAY { return fail(c.diags, "E0303", "push() requires an array as its first argument, found " + tstr(t), e.pos, "") }
    let _ = try val(c, call_args[1].value, some(inner_of(t)), false)
    return ok(Type.Unit)
  }
  if name == "pop" {
    let _ = try arg_count(c, call_args, e.pos, 1, "pop(a: [T]) -> T")
    let t = try val(c, call_args[0].value, none, false)
    if tk(t) == K_ERR { return ok(Type.Err) }
    if tk(t) != K_ARRAY { return fail(c.diags, "E0303", "pop() requires an array, found " + tstr(t), e.pos, "") }
    return ok(inner_of(t))
  }
  if name == "ok" {
    let _ = try arg_count(c, call_args, e.pos, 1, "ok(value: T) -> T!")
    let t = try val(c, call_args[0].value, want_inner(want, K_RES), false)
    return ok(Type.Res(widen_fn(t, want_inner(want, K_RES))))
  }
  if name == "err" {
    let _ = try arg_count(c, call_args, e.pos, 1, "err(message: Str) -> T!")
    let _ = try val(c, call_args[0].value, some(Type.Str), false)
    if wk(want) != K_RES {
      return fail(c.diags, "E0304", "cannot infer the result type of err(...) here", e.pos,
        "use it where a result type is expected, e.g. `return err(\"...\")` in a function returning T!, or `let r: Int! = err(\"...\")`")
    }
    return ok(unwrap(want))
  }
  if name == "unwrap" {
    let _ = try arg_count(c, call_args, e.pos, 1, "unwrap(x: T?) -> T")
    let t = try val(c, call_args[0].value, none, false)
    let k = tk(t)
    if k == K_ERR { return ok(Type.Err) }
    if k == K_RES {
      add_unique(c.cur.calls, "__panic_store")
      return ok(inner_of(t))
    }
    if k != K_OPT { return fail(c.diags, "E0303", "unwrap() requires an optional (T?) or a result (T!), found " + tstr(t), e.pos, "") }
    return ok(inner_of(t))
  }
  if name == "panic" {
    let _ = try arg_count(c, call_args, e.pos, 1, "panic(message: Str)")
    let _ = try val(c, call_args[0].value, some(Type.Str), false)
    add_unique(c.cur.calls, "__panic_store")
    return ok(Type.Never)
  }
  if name == "exit" {
    let _ = try arg_count(c, call_args, e.pos, 1, "exit(code: Int) uses env")
    let _ = try val(c, call_args[0].value, some(Type.Int), false)
    let _ = try need_effect(c, "env", e.pos, "exit")
    add_unique(c.cur.intr, "__exit")
    return ok(Type.Never)
  }
  // assert: the message may be left out (models write `assert(x == 1)` from habit, and the
  // trap names the line anyway); the call then gets the message "assertion failed"
  if len(call_args) == 1 {
    push(call_args, Arg(name: "", value: mk_expr(ExprKind.StrLit("assertion failed"), e.pos), pos: e.pos))
  }
  let _ = try arg_count(c, call_args, e.pos, 2, "assert(condition: Bool, message: Str), or assert(condition: Bool)")
  let _ = try val(c, call_args[0].value, some(Type.Bool), false)
  let _ = try val(c, call_args[1].value, some(Type.Str), false)
  add_unique(c.cur.calls, "__panic_store")
  return ok(Type.Unit)
}

// ---- anonymous functions ------------------------------------------------------

fn lambda_body(c: Checker, lam: FnInfo, decl: FnDecl, before: Int) -> Bool! {
  for p in lam.params { let _ = try declare(c, p.name, p.ty, false, p.pos) }
  check_block(c, decl.body)
  if len(c.diags) == before && tk(lam.ret) != K_UNIT && !diverges(decl.body) {
    return fail(c.diags, "E0306", "this function must return a value of type " + tstr(lam.ret) + " on every path", decl.end_pos,
      "add a `return` at the end of the function (or in every branch)")
  }
  return ok(true)
}

// Checks an anonymous function. Its body is a separate function context that
// can read (capture by value) immutable variables of the enclosing functions.
fn lambda_expr(c: Checker, e: Expr, decl: FnDecl) -> Type! {
  decl.prelude = c.cur.prelude
  let lam = new_fn_info(c.cur.name + ".fn@" + Str(e.pos.line), decl, true, c.cur.calls, c.cur.intr, empty_strs(), empty_types(), "")
  let _ = try resolve_signature(c, lam)
  push(c.ctxs, FnCtx(f: c.cur, scopes: c.scopes, loops: c.loops))
  let before = len(c.diags)
  c.cur = lam
  let top: Map<Local> = map_new()
  c.scopes = [top]
  let no_loops: [Stmt] = []
  c.loops = no_loops
  let r = lambda_body(c, lam, decl, before)
  let saved = pop(c.ctxs)
  c.cur = saved.f
  c.scopes = saved.scopes
  c.loops = saved.loops
  let _ = try r
  e.lam = some(lam)
  return ok(fn_value_type(lam))
}

// ---- statements -------------------------------------------------------------

fn check_block(c: Checker, stmts: [Stmt]) {
  let scope: Map<Local> = map_new()
  push(c.scopes, scope)
  for s in stmts {
    match check_stmt(c, s) {
      ok(_) { }
      err(_) { }
    }
  }
  let _ = pop(c.scopes)
}

fn let_type(c: Checker, annotation: TypeNode?, init: Expr) -> Type! {
  match annotation {
    some(node) {
      let want = try resolve_type(c, node)
      let _ = try val(c, init, some(want), false)
      return ok(want)
    }
    none { return val(c, init, none, false) }
  }
}

fn check_stmt(c: Checker, s: Stmt) -> Bool! {
  match s.kind {
    StmtKind.Let(is_mut, name, annotation, init) {
      if init.internal && ident_name(init) == "match@value" {
        // `let x = match ...`: the arms that follow give x its value; its type is the annotation,
        // or that of the first arm with a value
        var lt = Type.Err
        match annotation {
          some(a) { lt = try resolve_type(c, a) }
          none { }
        }
        let local = try declare(c, name, lt, is_mut, s.pos)
        local.defining = true
        local.pending = tk(lt) == K_ERR
        let nothing: [Stmt] = []
        s.kind = StmtKind.If(mk_expr(ExprKind.BoolLit(true), s.pos), nothing, none)
        return ok(true)
      }
      match let_type(c, annotation, init) {
        err(e) {
          // Declare the name anyway so later uses do not cascade into more errors.
          if name != "_" {
            let n = len(c.diags)
            match declare(c, name, Type.Err, is_mut, s.pos) {
              ok(_) { }
              err(_) { truncate_diags(c, n) }
            }
          }
          return err(e)
        }
        ok(ty) {
          var lt = ty
          if tk(ty) == K_NEVER { lt = Type.Err }
          if starts_with(s.ename, "tuple ") && tk(lt) != K_ERR {
            // the value of `let (a, b) = ...` (written by the parser): a tuple with that many parts
            let want_n = substr(s.ename, 6, len(s.ename))
            let shown = tuple_shown(tstr_raw(lt))
            var got_n = ""
            if len(shown) > 0 {
              let raw = tstr_raw(lt)
              got_n = substr(raw, find(raw, "Tuple", 0) + 5, find(raw, "Tuple", 0) + 6)
            }
            if got_n != want_n {
              var what = "this value is " + tstr(lt) + ", not a tuple"
              if len(got_n) > 0 { what = "this value has " + got_n + " parts" }
              // declared anyway (with no type), so that the names taken from it are not reported again
              let _ = declare(c, name, Type.Err, is_mut, s.pos)
              return fail(c.diags, "E0300", "`let (...)` with " + want_n + " names needs a tuple of " + want_n + " parts; " + what, s.pos,
                "give one name per part (`_` skips a part)")
            }
          }
          let local = try declare(c, name, lt, is_mut, s.pos)
          s.local = local.id
          return ok(true)
        }
      }
    }
    StmtKind.Assign(op, target, value) { return check_assign(c, s, op, target, value) }
    StmtKind.If(cond, then, els) {
      let _ = try val(c, cond, some(Type.Bool), false)
      let _ = try pair_loop_over_map(c, then)
      check_block(c, then)
      match els {
        some(b) { check_block(c, b) }
        none { }
      }
      return ok(true)
    }
    StmtKind.While(cond, body) {
      let _ = try val(c, cond, some(Type.Bool), false)
      push(c.loops, s)
      check_block(c, body)
      let _ = pop(c.loops)
      return ok(true)
    }
    StmtKind.For(name, from, to, body) {
      let _ = try val(c, from, some(Type.Int), false)
      let _ = try val(c, to, some(Type.Int), false)
      let scope: Map<Local> = map_new()
      push(c.scopes, scope)
      match declare(c, name, Type.Int, false, s.pos) {
        err(e) {
          let _ = pop(c.scopes)
          return err(e)
        }
        ok(local) { s.local = local.id }
      }
      push(c.loops, s)
      check_block(c, body)
      let _ = pop(c.loops)
      let _ = pop(c.scopes)
      return ok(true)
    }
    StmtKind.ForIn(name, iter, body) {
      var it = try val(c, iter, none, false)
      let kf = map_fn(c, it, "keys")
      if len(kf) > 0 {
        // `for k in m` on a Map / IntMap goes over its keys: the iterated value becomes map_keys(m)
        let inner = Expr(kind: iter.kind, pos: iter.pos, ty: iter.ty, sym: iter.sym, num: iter.num, ref: iter.ref, ck: iter.ck, oty: iter.oty, lam: iter.lam,
          rng: iter.rng, rlo: iter.rlo, rhi: iter.rhi, hv: iter.hv, hf: iter.hf, pre: true, fx: iter.fx, internal: iter.internal)
        iter.kind = ExprKind.Call(mk_expr(ExprKind.Ident(kf), iter.pos), [Arg(name: "", value: inner, pos: iter.pos)])
        iter.sym = SYM_NONE
        iter.ck = CK_NONE
        iter.ref = ""
        iter.internal = true
        it = try val(c, iter, none, false)
      }
      let k = tk(it)
      if k != K_ARRAY && k != K_ERR {
        var hint = ""
        if k == K_STR { hint = "iterate over bytes with `for i in 0..len(s) { let b = s[i] }`" }
        if k == K_INT { hint = "to count, write `for i in 0..n`" }
        return fail(c.diags, "E0303", "'for ... in' requires an array or a range 'a..b', found " + tstr(it), iter.pos, hint)
      }
      var et = Type.Err
      if k == K_ARRAY { et = inner_of(it) }
      let scope: Map<Local> = map_new()
      push(c.scopes, scope)
      match declare(c, name, et, false, s.pos) {
        err(e) {
          let _ = pop(c.scopes)
          return err(e)
        }
        ok(local) { s.local = local.id }
      }
      push(c.loops, s)
      check_block(c, body)
      let _ = pop(c.loops)
      let _ = pop(c.scopes)
      return ok(true)
    }
    StmtKind.Return(value) {
      if tk(c.cur.ret) == K_UNIT {
        match value {
          some(v) {
            return fail(c.diags, "E0300", "function '" + c.cur.name + "' has no return type but returns a value", v.pos,
              "add a return type: fn " + c.cur.name + "(...) -> Type")
          }
          none { }
        }
      } else {
        match value {
          none { return fail(c.diags, "E0300", "function '" + c.cur.name + "' must return a value of type " + tstr(c.cur.ret), s.pos, "") }
          some(v) { let _ = try val(c, v, some(c.cur.ret), true) }
        }
      }
      return ok(true)
    }
    StmtKind.Break {
      if len(c.loops) == 0 { return fail(c.diags, "E0310", "'break' used outside of a loop", s.pos, "") }
      c.loops[len(c.loops) - 1].has_break = true
      return ok(true)
    }
    StmtKind.Continue {
      if len(c.loops) == 0 { return fail(c.diags, "E0310", "'continue' used outside of a loop", s.pos, "") }
      return ok(true)
    }
    StmtKind.Match(subject, arms) { return check_match(c, s, subject, arms) }
    StmtKind.ExprStmt(e) {
      if e.internal && starts_with(ident_name(e), "match@done:") {
        // written by the parser after the match of `let x = match ...`
        let nm = substr(ident_name(e), 11, len(ident_name(e)))
        match find_in(c.scopes, nm) {
          some(l) {
            l.defining = false
            if l.pending {
              // every arm left without a value: what follows is not reached
              l.pending = false
              l.ty = Type.Int
              c.cur.locals[l.id] = Type.Int
            }
          }
          none { }
        }
        let nothing: [Stmt] = []
        s.kind = StmtKind.If(mk_expr(ExprKind.BoolLit(true), s.pos), nothing, none)
        return ok(true)
      }
      let t = try expr(c, e, none)
      let k = tk(t)
      // The value of a call may be dropped (`push_task(...)`, `map_remove(m, k)`, `try save(x)`),
      // except a result: an error must not disappear unseen. Other expressions have no effect.
      var dropped_call = false
      match e.kind {
        ExprKind.Call(_, _) { dropped_call = true }
        ExprKind.Try(inner) {
          match inner.kind {
            ExprKind.Call(_, _) { dropped_call = true }
            _ { }
          }
        }
        _ { }
      }
      // A standard function without effects that changes none of its arguments does
      // nothing when its value is dropped: `reverse(xs)` alone is a mistake.
      if dropped_call && k != K_UNIT && k != K_NEVER && k != K_ERR && k != K_RES {
        let pure = pure_std_call(c, e)
        if pure == "m[k]" {
          return fail(c.diags, "E0305", "the value of this map entry is not used", e.pos, "reading `m[k]` changes nothing: use the value, e.g. `let v = m[k] ?? 0`, or store one with `m[k] = v`")
        }
        if len(pure) > 0 {
          return fail(c.diags, "E0305", "the value of '" + pure + "' is not used, and '" + pure + "' changes nothing", e.pos,
            "'" + pure + "' returns a new value and leaves its arguments as they are: use the result, e.g. `x = " + pure + "(...)` or `return " + pure + "(...)`")
        }
      }
      if k != K_UNIT && k != K_NEVER && k != K_ERR && (k == K_RES || !dropped_call) {
        var unused_hint = "this expression has no effect: assign it (`let x = ...`), or write `let _ = ...` if that is intended"
        if k == K_RES {
          unused_hint = "handle the result with `try`, `match` or `unwrap`; to discard it explicitly write `let _ = ...`"
          if tk(c.cur.ret) != K_RES {
            unused_hint = "handle the result with `match x { ok(_) { } err(e) { ... } }` or `unwrap(x)` (`try` is not available: '" + c.cur.name + "' does not return a result); to discard it explicitly write `let _ = ...`"
          }
        } else if same(t, c.cur.ret) {
          unused_hint = "to return this value write `return ...` (there is no implicit return); to discard it write `let _ = ...`"
        }
        return fail(c.diags, "E0305", "unused value of type " + tstr(t), e.pos, unused_hint)
      }
      return ok(true)
    }
  }
}

fn check_assign(c: Checker, s: Stmt, op: Str, target: Expr, value: Expr) -> Bool! {
  var tt = Type.Err
  match target.kind {
    ExprKind.Ident(name) {
      match try lookup(c, name, target.pos) {
        none {
          // reports an undefined name; otherwise it names a constant or a function
          let _ = try expr(c, target, none)
          return fail(c.diags, "E0307", "cannot assign to '" + ident_name(target) + "': it is not a variable", s.pos, "only variables declared with `var` can be assigned")
        }
        some(l) {
          if s.ename == "match value" {
            // an arm of `let x = match ...` giving x its value
            if l.pending {
              let vt = try val(c, value, none, true)
              if tk(vt) != K_NEVER && tk(vt) != K_ERR {
                l.ty = vt
                c.cur.locals[l.id] = vt
                l.pending = false
              }
              target.sym = SYM_LOCAL
              target.num = l.id
              target.ty = l.ty
              return ok(true)
            }
            let tv = try val(c, value, some(l.ty), true)
            target.sym = SYM_LOCAL
            target.num = l.id
            target.ty = l.ty
            return ok(true)
          }
          if !l.is_mut {
            return fail(c.diags, "E0307", "cannot assign to '" + name + "': it is immutable", s.pos,
              "declare it with 'var " + name + " = ...' instead of 'let' to allow reassignment")
          }
        }
      }
      tt = try expr(c, target, none)
    }
    ExprKind.Index(base, idx) {
      let bt = try val(c, base, none, false)
      base.pre = true
      let sf = map_fn(c, bt, "set")
      if len(sf) > 0 {
        // m[k] = v on a Map / IntMap is map_set(m, k, v)
        if op != "=" {
          return fail(c.diags, "E0303", "'" + op + "' cannot be applied to an entry of a map (it may be missing)", s.pos,
            "write the whole value: `m[k] = (m[k] ?? 0) + 1`")
        }
        let set_args = [Arg(name: "", value: base, pos: base.pos), Arg(name: "", value: idx, pos: idx.pos), Arg(name: "", value: value, pos: value.pos)]
        let set_call = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident(sf), target.pos), set_args), target.pos)
        set_call.internal = true
        s.kind = StmtKind.ExprStmt(set_call)
        let _ = try expr(c, set_call, none)
        return ok(true)
      }
      tt = try expr(c, target, none)
      if tk(base.ty) == K_STR {
        return fail(c.diags, "E0307", "strings are immutable; their bytes cannot be assigned", s.pos, "build a new string, e.g. with bytes()/from_bytes() or concatenation")
      }
    }
    _ {
      tt = try expr(c, target, none)
      if target.ck != CK_FIELD { return fail(c.diags, "E0307", "invalid assignment target", s.pos, "") }
      let f = unwrap(map_get(c.structs, target.ref)).fields[target.num]
      if !f.is_mut {
        return fail(c.diags, "E0307", "cannot assign to field '" + f.name + "': it is immutable", s.pos,
          "declare the field as 'var " + f.name + ": " + tstr(f.ty) + "' in struct '" + target.ref + "' to make it mutable")
      }
    }
  }
  let vt = try val(c, value, some(tt), false)
  if op == "=" { return ok(true) }
  let k = tk(tt)
  if k == K_ERR || tk(vt) == K_ERR { return ok(true) }
  let bop = substr(op, 0, 1)
  let valid = k == K_INT || (k == K_FLOAT && bop != "%") || (k == K_STR && bop == "+")
  if !valid { return fail(c.diags, "E0303", "operator '" + op + "' is not defined for " + tstr(tt), s.pos, "") }
  if k == K_STR { add_unique(c.cur.calls, "__str_concat") }
  s.oty = tt
  return ok(true)
}

fn pattern_pos(p: Pattern) -> Pos {
  match p {
    Pattern.Wild(pos) { return pos }
    Pattern.NoneP(pos) { return pos }
    Pattern.SomeP(_, pos) { return pos }
    Pattern.OkP(_, pos) { return pos }
    Pattern.ErrP(_, pos) { return pos }
    Pattern.Variant(_, _, _, pos) { return pos }
  }
}

// Checks one arm: declares its bindings in a new scope, then checks its body.
fn arm_body(c: Checker, a: Arm, names: [Str], types: [Type], poss: [Pos]) -> Bool! {
  let scope: Map<Local> = map_new()
  push(c.scopes, scope)
  let locals: [Int] = []
  for i in 0..len(names) {
    if names[i] == "_" {
      push(locals, -1)
      continue
    }
    match declare(c, names[i], types[i], false, poss[i]) {
      err(e) {
        let _ = pop(c.scopes)
        return err(e)
      }
      ok(local) { push(locals, local.id) }
    }
  }
  a.locals = locals
  check_block(c, a.body)
  let _ = pop(c.scopes)
  return ok(true)
}

fn payload_names(n: Int) -> Str {
  if n == 0 { return "" }
  let parts: [Str] = []
  for i in 0..n { push(parts, "v" + Str(i)) }
  return "(" + join(parts, ", ") + ")"
}

fn check_match(c: Checker, s: Stmt, subject: Expr, arms: [Arm]) -> Bool! {
  // "if let" / "while let" when the parser wrote this match for one of them
  let form = s.ename
  s.ename = ""
  let st = try val(c, subject, none, false)
  let k = tk(st)
  if k == K_ERR {
    for a in arms { check_block(c, a.body) }
    return ok(true)
  }
  if len(arms) == 0 { return fail(c.diags, "E0308", "match has no arms", s.pos, "") }
  var saw_wild = false
  let no_names: [Str] = []
  let no_types: [Type] = []
  let no_poss: [Pos] = []
  if k == K_ENUM {
    let en = unwrap(map_get(c.enums, name_of(st)))
    let seen = [false; len(en.variants)]
    var covered = 0
    for a in arms {
      let ppos = pattern_pos(a.pat)
      if saw_wild { return fail(c.diags, "E0309", "unreachable match arm after '_'", ppos, "the wildcard arm '_' must be last") }
      match a.pat {
        Pattern.Wild(_) {
          saw_wild = true
          let _ = try arm_body(c, a, no_names, no_types, no_poss)
        }
        Pattern.Variant(pename, vname, binds, _) {
          var expected = en.name
          if len(en.tmpl) > 0 { expected = en.tmpl }
          if pename != expected {
            return fail(c.diags, "E0300", "pattern is for enum '" + pename + "' but the matched value has type " + en.name, ppos, "")
          }
          let tag = variant_index(en, vname)
          if tag < 0 { return unknown_variant(c, en.name, variant_names(en), vname, ppos) }
          if seen[tag] { return fail(c.diags, "E0309", "duplicate match arm for '" + en.name + "." + vname + "'", ppos, "") }
          seen[tag] = true
          covered += 1
          let v = en.variants[tag]
          if len(binds) != len(v.fields) {
            return fail(c.diags, "E0301", "pattern '" + en.name + "." + v.name + "' must bind " + Str(len(v.fields)) + " value(s), found " + Str(len(binds)), ppos,
              "write " + en.name + "." + v.name + payload_names(len(v.fields)) + "; use '_' to ignore a value")
          }
          a.tag = tag
          let names: [Str] = []
          let poss: [Pos] = []
          for b in binds {
            push(names, b.name)
            push(poss, b.pos)
          }
          let _ = try arm_body(c, a, names, v.fields, poss)
        }
        _ { return fail(c.diags, "E0300", "pattern does not match type " + tstr(st), ppos, "use patterns of the form " + en.name + ".Variant") }
      }
    }
    if !saw_wild && covered < len(en.variants) {
      let missing: [Str] = []
      let add: [Str] = []
      for i in 0..len(en.variants) {
        if !seen[i] {
          let v = en.variants[i]
          push(missing, en.name + "." + v.name)
          push(add, en.name + "." + v.name + payload_names(len(v.fields)) + " { ... }")
        }
      }
      return fail(c.diags, "E0308", "match is not exhaustive: missing " + join(missing, ", "), s.pos,
        "add arms: " + join(add, "  ") + "  \xe2\x80\x94 or a wildcard arm: _ { ... }")
    }
    if en.plain { s.mk = MK_TAG } else { s.mk = MK_ENUM }
    s.ename = en.name
    return ok(true)
  }
  if k == K_OPT {
    var has_some = false
    var has_none = false
    for a in arms {
      let ppos = pattern_pos(a.pat)
      if saw_wild { return fail(c.diags, "E0309", "unreachable match arm after '_'", ppos, "the wildcard arm '_' must be last") }
      match a.pat {
        Pattern.Wild(_) {
          saw_wild = true
          let _ = try arm_body(c, a, no_names, no_types, no_poss)
        }
        Pattern.SomeP(bind, _) {
          if has_some { return fail(c.diags, "E0309", "duplicate match arm for 'some'", ppos, "") }
          has_some = true
          let _ = try arm_body(c, a, [bind], [inner_of(st)], [ppos])
        }
        Pattern.NoneP(_) {
          if has_none { return fail(c.diags, "E0309", "duplicate match arm for 'none'", ppos, "") }
          has_none = true
          let _ = try arm_body(c, a, no_names, no_types, no_poss)
        }
        _ { return fail(c.diags, "E0300", "pattern does not match type " + tstr(st), ppos, "an optional is matched with `some(x) { ... }` and `none { ... }`") }
      }
    }
    if !saw_wild && !(has_some && has_none) {
      if has_some { return fail(c.diags, "E0308", "match is not exhaustive: missing 'none'", s.pos, "add the arm: none { ... }") }
      return fail(c.diags, "E0308", "match is not exhaustive: missing 'some(x)'", s.pos, "add the arm: some(x) { ... }")
    }
    s.mk = MK_OPT
    return ok(true)
  }
  if k == K_RES {
    var has_ok = false
    var has_err_arm = false
    for a in arms {
      let ppos = pattern_pos(a.pat)
      if saw_wild { return fail(c.diags, "E0309", "unreachable match arm after '_'", ppos, "the wildcard arm '_' must be last") }
      match a.pat {
        Pattern.Wild(_) {
          saw_wild = true
          let _ = try arm_body(c, a, no_names, no_types, no_poss)
        }
        Pattern.OkP(bind, _) {
          if has_ok { return fail(c.diags, "E0309", "duplicate match arm for 'ok'", ppos, "") }
          has_ok = true
          let _ = try arm_body(c, a, [bind], [inner_of(st)], [ppos])
        }
        Pattern.ErrP(bind, _) {
          if has_err_arm { return fail(c.diags, "E0309", "duplicate match arm for 'err'", ppos, "") }
          has_err_arm = true
          let _ = try arm_body(c, a, [bind], [Type.Str], [ppos])
        }
        _ { return fail(c.diags, "E0300", "pattern does not match type " + tstr(st), ppos, "a result is matched with `ok(v) { ... }` and `err(e) { ... }`") }
      }
    }
    if !saw_wild && !(has_ok && has_err_arm) {
      if has_ok { return fail(c.diags, "E0308", "match is not exhaustive: missing 'err(e)'", s.pos, "add the arm: err(e) { ... }") }
      return fail(c.diags, "E0308", "match is not exhaustive: missing 'ok(v)'", s.pos, "add the arm: ok(v) { ... }")
    }
    s.mk = MK_RES
    return ok(true)
  }
  if len(form) > 0 {
    return fail(c.diags, "E0303", "'" + form + "' requires an enum, optional (T?) or result (T!) value, found " + tstr(st), subject.pos,
      "`" + form + " some(x) = value` needs an optional value; for other types compare with `if value == ...`")
  }
  return fail(c.diags, "E0303", "'match' requires an enum, optional (T?) or result (T!) value, found " + tstr(st), subject.pos,
    "use if / else if chains for other types; a match on values must begin with a literal or a plain constant name (`0 { ... }`, `LIMIT { ... }`): put such an arm first")
}

// ---- control flow -------------------------------------------------------------

// A statement list "diverges" if control can never reach its end.
fn diverges(stmts: [Stmt]) -> Bool {
  for s in stmts {
    if diverges_stmt(s) { return true }
  }
  return false
}

fn diverges_stmt(s: Stmt) -> Bool {
  match s.kind {
    StmtKind.Return(_) { return true }
    StmtKind.ExprStmt(e) { return tk(e.ty) == K_NEVER }
    StmtKind.If(cond, then, els) {
      // `if true { ... }` is its block (the parser writes value matches and `for i, x in` this way)
      match cond.kind {
        ExprKind.BoolLit(always) {
          if always { return diverges(then) }
        }
        _ { }
      }
      match els {
        some(b) { return diverges(then) && diverges(b) }
        none { return false }
      }
    }
    StmtKind.Match(_, arms) {
      if len(arms) == 0 { return false }
      for a in arms {
        if !diverges(a.body) { return false }
      }
      return true
    }
    StmtKind.While(cond, _) {
      match cond.kind {
        ExprKind.BoolLit(b) { return b && !s.has_break }
        _ { return false }
      }
    }
    _ { return false }
  }
}

// ---- functions and the whole program ------------------------------------------

fn check_fn(c: Checker, f: FnInfo) {
  c.cur = f
  c.depth = 0
  let top: Map<Local> = map_new()
  c.scopes = [top]
  let no_loops: [Stmt] = []
  c.loops = no_loops
  c.tenv = TEnv(names: f.tparams, types: f.targs)
  c.lenient = f.unknown_args
  let first_error = len(c.diags)
  for p in f.params {
    match declare(c, p.name, p.ty, false, p.pos) {
      ok(_) { }
      err(_) { return }
    }
  }
  let before = len(c.diags)
  check_block(c, f.decl.body)
  if len(c.diags) == before && tk(f.ret) != K_UNIT && !diverges(f.decl.body) {
    let ep = f.decl.end_pos
    push(c.diags, Diag(code: "E0306", msg: "function '" + f.name + "' must return a value of type " + tstr(f.ret) + " on every path",
      file: ep.file, line: ep.line, col: ep.col, hint: "add a `return` at the end of the function (or in every branch)"))
  }
  if len(f.tmpl) > 0 && !f.unknown_args {
    for i in first_error..len(c.diags) { c.diags[i].msg = c.diags[i].msg + " (in " + f.name + ")" }
  }
}

// Functions (including generic instances created along the way) are checked once each.
fn check_all(c: Checker) {
  var i = 0
  while i < len(c.fn_order) {
    let f = c.fn_order[i]
    i += 1
    if f.checked || f.broken { continue }
    f.checked = true
    check_fn(c, f)
  }
}

fn dummy_decl() -> FnDecl {
  let tparams: [Str] = []
  let params: [Param] = []
  let effects: [EffectRef] = []
  let body: [Stmt] = []
  let p = Pos(line: 0, col: 0, file: 0)
  return FnDecl(name: "", is_pub: false, tparams: tparams, params: params, ret: none, effects: effects, body: body,
    pos: p, end_pos: p, prelude: false, tok_start: 0)
}

// Checks a whole program. `items` holds the declarations of all files (the
// prelude first); `toks` the tokens of every file, by file index.
fn check_program(items: [Item], toks: [[Token]], prelude_file: Int, diags: [Diag], mods: [Str]) -> Checker {
  let fn_order: [FnInfo] = []
  let generic_order: [Item] = []
  let ctxs: [FnCtx] = []
  let scopes: [Map<Local>] = []
  let loops: [Stmt] = []
  let c = Checker(diags: diags, toks: toks, mods: mods, prelude_file: prelude_file,
    structs: map_new(), enums: map_new(), fns: map_new(), consts: map_new(), generics: map_new(),
    fn_order: fn_order, generic_order: generic_order, tenv: no_env(), instances: 0, lenient: false, depth: 0,
    used_tests: empty_strs(), called_generics: empty_strs(), inst_keys: map_new(), inst_names: map_new(), inst_depth: map_new(), inst_size: map_new(),
    cur: new_fn_info("", dummy_decl(), false, empty_strs(), empty_strs(), empty_strs(), empty_types(), ""),
    scopes: scopes, loops: loops, ctxs: ctxs)

  // Pass 1: names. Only declarations that were registered take part in pass 2.
  let registered: [Item] = []
  for it in items {
    match collect(c, it) {
      ok(_) { push(registered, it) }
      err(_) { }
    }
  }
  // Pass 2: signatures, by kind (structs, enums, constants, functions).
  for kind in 0..4 {
    for it in registered {
      var this_kind = -1
      match it {
        Item.Struct(_) { this_kind = 0 }
        Item.Enum(_) { this_kind = 1 }
        Item.Const(_) { this_kind = 2 }
        Item.Fn(_) { this_kind = 3 }
        Item.Import(_, _, _) { }
      }
      if this_kind == kind {
        match resolve_item(c, it) {
          ok(_) { }
          err(_) { }
        }
      }
    }
  }
  // Pass 3: function bodies.
  check_all(c)
  // A generic function that is never called has no concrete instance. It is still
  // checked once with unknown type arguments, which finds every error that does
  // not depend on the type arguments (undefined names, wrong arity, effects, ...).
  for g in c.generic_order {
    match g {
      Item.Fn(d) {
        if !d.prelude && !contains(c.called_generics, d.name) {
          let unknown: [Type] = []
          for tp in d.tparams { push(unknown, Type.Err) }
          c.tenv = no_env()
          match inst_fn(c, d, unknown, d.pos) {
            ok(_) { }
            err(_) { }
          }
        }
      }
      // a generic type that is never used: its field types are still checked
      Item.Struct(d) {
        if !d.prelude && !contains(c.called_generics, d.name) {
          let env = no_env()
          for tp in d.tparams { env_set(env, tp, Type.Err) }
          c.tenv = env
          for f in d.fields {
            match resolve_type(c, f.ty) {
              ok(_) { }
              err(_) { }
            }
          }
        }
      }
      Item.Enum(d) {
        if !d.prelude && !contains(c.called_generics, d.name) {
          let env = no_env()
          for tp in d.tparams { env_set(env, tp, Type.Err) }
          c.tenv = env
          for v in d.variants {
            for ft in v.fields {
              match resolve_type(c, ft) {
                ok(_) { }
                err(_) { }
              }
            }
          }
        }
      }
      _ { }
    }
  }
  check_all(c)
  c.tenv = no_env()
  c.lenient = false

  // The same template error can be found once per instantiation: report it once.
  let seen: Map<Bool> = map_new()
  let unique: [Diag] = []
  for d in c.diags {
    let key = Str(d.file) + ":" + Str(d.line) + ":" + Str(d.col) + ":" + d.code
    if !map_has(seen, key) {
      map_set(seen, key, true)
      push(unique, d)
    }
  }
  while len(c.diags) > 0 { let _ = pop(c.diags) }
  for d in unique { push(c.diags, d) }
  sort_diags(c.diags)
  return c
}
