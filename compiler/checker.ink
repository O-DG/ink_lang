// Type and effect checker, part 1: program state, declarations, types and generics.
// (Part 2, check_body.ink, checks function bodies.)
//
// The checker annotates the syntax tree (Expr.ty, Expr.sym, ...) and fills the
// tables in Checker. Every error is recorded with `fail` and unwinds with `try`
// to the nearest statement or declaration, which carries on with the next one.
import "types.ink"
import "lexer.ink"
import "parser.ink"

// defining: the variable of `let x = match ...` while its arms are checked (it may not be read);
// pending: its type is not known yet (the first arm with a value gives it)
struct Local { id: Int, name: Str, ty: Type, is_mut: Bool, var defining: Bool, var pending: Bool }

// The function being checked, saved while one of its anonymous functions is checked.
struct FnCtx { f: FnInfo, scopes: [Map<Local>], loops: [Stmt] }

// Type parameter bindings.
struct TEnv { names: [Str], types: [Type] }

struct Checker {
  diags: [Diag]
  toks: [[Token]]               // tokens of every file, to re-parse generic functions
  mods: [Str]                   // module name of every file ("" = none)
  prelude_file: Int
  structs: Map<StructInfo>
  enums: Map<EnumInfo>
  fns: Map<FnInfo>
  consts: Map<ConstInfo>
  generics: Map<Item>           // generic declarations (templates), by name
  fn_order: [FnInfo]            // every function in creation order
  generic_order: [Item]
  var tenv: TEnv                // bindings while resolving types inside a generic instance
  var instances: Int
  var lenient: Bool             // checking a generic body with unknown type arguments
  var depth: Int                // nesting of the expression being checked
  used_tests: [Str]             // `test_...` functions that other code calls or takes as a value
  called_generics: [Str]        // generic functions instantiated with concrete types, and generic types instantiated at all
  inst_keys: Map<Str>           // structural key of an instance -> its unique name
  inst_names: Map<Bool>
  inst_depth: Map<Int>
  inst_size: Map<Int>
  var cur: FnInfo
  var scopes: [Map<Local>]
  var loops: [Stmt]
  ctxs: [FnCtx]
}

fn no_env() -> TEnv {
  let names: [Str] = []
  let types: [Type] = []
  return TEnv(names: names, types: types)
}

fn tenv_get(env: TEnv, name: Str) -> Type? {
  for i in 0..len(env.names) {
    if env.names[i] == name { return some(env.types[i]) }
  }
  return none
}

fn env_has(env: TEnv, name: Str) -> Bool {
  for n in env.names {
    if n == name { return true }
  }
  return false
}

fn env_set(env: TEnv, name: Str, ty: Type) {
  push(env.names, name)
  push(env.types, ty)
}

fn new_fn_info(name: Str, decl: FnDecl, is_lambda: Bool, calls: [Str], intr: [Str], tparams: [Str], targs: [Type], tmpl: Str) -> FnInfo {
  let params: [ParamInfo] = []
  let effects: [Str] = []
  let locals: [Type] = []
  let captures: [Capture] = []
  return FnInfo(name: name, decl: decl, prelude: decl.prelude, is_pub: decl.is_pub, is_lambda: is_lambda, params: params,
    ret: Type.Unit, effects: effects, calls: calls, intr: intr, locals: locals, captures: captures,
    tparams: tparams, targs: targs, tmpl: tmpl, unknown_args: false, broken: false, checked: false)
}

fn empty_ints() -> [Int] {
  let out: [Int] = []
  return out
}

fn empty_strs() -> [Str] {
  let xs: [Str] = []
  return xs
}

fn empty_types() -> [Type] {
  let xs: [Type] = []
  return xs
}

// ---- items ------------------------------------------------------------------

const G_NONE: Int = 0
const G_FN: Int = 1
const G_STRUCT: Int = 2
const G_ENUM: Int = 3

fn item_name(it: Item) -> Str {
  match it {
    Item.Fn(d) { return d.name }
    Item.Struct(d) { return d.name }
    Item.Enum(d) { return d.name }
    Item.Const(d) { return d.name }
    Item.Import(p, _, _) { return p }
  }
}

fn item_pos(it: Item) -> Pos {
  match it {
    Item.Fn(d) { return d.pos }
    Item.Struct(d) { return d.pos }
    Item.Enum(d) { return d.pos }
    Item.Const(d) { return d.pos }
    Item.Import(_, _, p) { return p }
  }
}

fn item_prelude(it: Item) -> Bool {
  match it {
    Item.Fn(d) { return d.prelude }
    Item.Struct(d) { return d.prelude }
    Item.Enum(d) { return d.prelude }
    Item.Const(d) { return d.prelude }
    Item.Import(_, _, _) { return false }
  }
}

fn item_tparams(it: Item) -> [Str] {
  match it {
    Item.Fn(d) { return d.tparams }
    Item.Struct(d) { return d.tparams }
    Item.Enum(d) { return d.tparams }
    _ { return empty_strs() }
  }
}

fn item_kind(it: Item) -> Int {
  match it {
    Item.Fn(_) { return G_FN }
    Item.Struct(_) { return G_STRUCT }
    Item.Enum(_) { return G_ENUM }
    _ { return G_NONE }
  }
}

// Kind of the generic declaration called `name` (G_NONE if there is none).
fn generic_kind(c: Checker, name: Str) -> Int {
  match map_get(c.generics, name) {
    some(it) { return item_kind(it) }
    none { return G_NONE }
  }
}

// What a global name is already used for ("" if it is free).
fn global_kind(c: Checker, name: Str) -> Str {
  if is_type_name(name) { return "built-in type" }
  if is_poly(name) || is_float_fn(name) { return "built-in function" }
  let gk = generic_kind(c, name)
  if gk == G_FN { return "generic function" }
  if gk == G_STRUCT { return "generic struct" }
  if gk == G_ENUM { return "generic enum" }
  if map_has(c.structs, name) { return "struct" }
  if map_has(c.enums, name) { return "enum" }
  if map_has(c.consts, name) { return "constant" }
  match map_get(c.fns, name) {
    some(f) {
      if f.prelude { return "built-in function" }
      return "function"
    }
    none { return "" }
  }
}

// ---- type syntax -> types ----------------------------------------------------

fn known_effects() -> Str { return "io, fs, time, env, rand, net, proc, dev, ffi" }

fn check_effects(c: Checker, effects: [EffectRef], out: [Str]) -> Bool! {
  for e in effects {
    if !is_effect(e.name) { return fail(c.diags, "E0401", "unknown effect '" + e.name + "'", e.pos, "known effects: " + known_effects()) }
    add_unique(out, e.name)
  }
  return ok(true)
}

fn resolve_type(c: Checker, node: TypeNode) -> Type! {
  match node {
    TypeNode.Array(elem, _) { return ok(Type.Array(try resolve_type(c, elem))) }
    TypeNode.Opt(inner, pos) {
      let t = try resolve_type(c, inner)
      if tk(t) == K_OPT {
        // inside generic code this is caused by the type the code was used with: name it
        let binds: [Str] = []
        for k in 0..len(c.tenv.names) {
          if k < len(c.tenv.types) && tk(c.tenv.types[k]) == K_OPT { push(binds, c.tenv.names[k] + " = " + tstr(c.tenv.types[k])) }
        }
        if len(binds) > 0 {
          return fail(c.diags, "E0312", "nested optional types (T??) are not supported: this generic code is used with " + join(binds, ", ") + " and makes it optional again", pos,
            "this type or function cannot be used with an optional type argument: wrap the optional in a struct or enum where you use it")
        }
        return fail(c.diags, "E0312", "nested optional types (T??) are not supported", pos, "wrap the inner optional in a struct or enum")
      }
      return ok(Type.Opt(t))
    }
    TypeNode.Res(inner, _) { return ok(Type.Res(try resolve_type(c, inner))) }
    TypeNode.Fn(params, ret, effects, _) {
      let names: [Str] = []
      let _ = try check_effects(c, effects, names)
      sort_strs(names)
      let ptypes: [Type] = []
      for p in params { push(ptypes, try resolve_type(c, p)) }
      var rt = Type.Unit
      match ret {
        some(r) { rt = try resolve_type(c, r) }
        none { }
      }
      return ok(Type.Fn(FnType(params: ptypes, ret: rt, effects: names)))
    }
    TypeNode.Name(tname, targs, pos) {
      // a tuple type `(A, B)` (written by the parser) is the standard Tuple2, whatever the program defines
      var name = tname
      if starts_with(tname, "tuple@") {
        name = "Tuple" + substr(tname, 6, len(tname))
        if map_has(c.generics, "__std_" + name) { name = "__std_" + name }
      }
      if starts_with(name, "__") && pos.file != c.prelude_file && !starts_with(tname, "tuple@") {
        return fail(c.diags, "E0206", "type '" + name + "' is internal to the compiler and cannot be used in user code", pos, "")
      }
      match tenv_get(c.tenv, name) {
        some(bound) {
          if len(targs) > 0 { return fail(c.diags, "E0301", "type parameter '" + name + "' does not take type arguments", pos, "") }
          return ok(bound)
        }
        none { }
      }
      let gk = generic_kind(c, name)
      if gk == G_STRUCT || gk == G_ENUM {
        let g = unwrap(map_get(c.generics, name))
        let tps = item_tparams(g)
        let actual: [Type] = []
        for a in targs { push(actual, try resolve_type(c, a)) }
        if len(actual) != len(tps) {
          return fail(c.diags, "E0301", "type '" + name + "' takes " + Str(len(tps)) + " type argument(s), found " + Str(len(actual)), pos,
            "write " + name + "<" + join(tps, ", ") + "> with concrete types")
        }
        // map_get returns V?, so a Map of optionals would need V?? (reported here, not inside the prelude)
        if name == "Map" && item_prelude(g) && tk(actual[0]) == K_OPT {
          return fail(c.diags, "E0312", "the values of a Map cannot be optional (map_get would have to return " + tstr(actual[0]) + "?)", pos,
            "store the inner type and use map_has / map_remove for absent values, or wrap the optional in a struct")
        }
        return inst_type(c, g, actual)
      }
      if len(targs) > 0 { return fail(c.diags, "E0301", "type '" + name + "' does not take type arguments", pos, "") }
      if name == "Int" { return ok(Type.Int) }
      if name == "Float" { return ok(Type.Float) }
      if name == "Bool" { return ok(Type.Bool) }
      if name == "Str" { return ok(Type.Str) }
      if map_has(c.structs, name) { return ok(Type.Struct(name)) }
      if map_has(c.enums, name) { return ok(Type.Enum(name)) }
      var hint = ""
      let th = type_hint(name)
      if len(th) > 0 {
        hint = "did you mean '" + th + "'?"
      } else if name == "void" || name == "Unit" {
        hint = "functions that return nothing simply omit the `-> Type` part"
      } else {
        let cands = ["Int", "Float", "Bool", "Str"]
        for k in map_keys(c.structs) { push(cands, k) }
        for k in map_keys(c.enums) { push(cands, k) }
        let sug = closest(name, cands)
        if len(sug) > 0 { hint = "did you mean '" + sug + "'?" }
      }
      if len(hint) == 0 { hint = "built-in types are Int, Float, Bool, Str, [T] and T?" }
      return fail(c.diags, "E0203", "unknown type '" + name + "'", pos, hint)
    }
  }
}

// Resolves a type under the given type parameter bindings.
fn resolve_in(c: Checker, env: TEnv, node: TypeNode) -> Type! {
  let saved = c.tenv
  c.tenv = env
  let r = resolve_type(c, node)
  c.tenv = saved
  return r
}

// ---- generics -----------------------------------------------------------------
// Generic declarations are templates. Concrete instances such as `Pair<Int, Str>`
// are created on demand; they are identified by the structural keys of their
// type arguments and given a unique readable name.

fn tdepth(c: Checker, t: Type) -> Int {
  match t {
    Type.Array(e) { return 1 + tdepth(c, e) }
    Type.Opt(e) { return 1 + tdepth(c, e) }
    Type.Res(e) { return 1 + tdepth(c, e) }
    Type.Fn(f) {
      var d = tdepth(c, f.ret)
      for p in f.params { d = max(d, tdepth(c, p)) }
      return 1 + d
    }
    Type.Struct(n) { return map_get(c.inst_depth, n) ?? 0 }
    Type.Enum(n) { return map_get(c.inst_depth, n) ?? 0 }
    _ { return 0 }
  }
}

// Number of nodes in a type (generic instances count their arguments).
fn tsize(c: Checker, t: Type) -> Int {
  match t {
    Type.Array(e) { return 1 + tsize(c, e) }
    Type.Opt(e) { return 1 + tsize(c, e) }
    Type.Res(e) { return 1 + tsize(c, e) }
    Type.Fn(f) {
      var n = 1 + tsize(c, f.ret)
      for p in f.params { n += tsize(c, p) }
      return n
    }
    Type.Struct(n) { return map_get(c.inst_size, n) ?? 1 }
    Type.Enum(n) { return map_get(c.inst_size, n) ?? 1 }
    _ { return 1 }
  }
}

fn inst_name(c: Checker, gname: Str, gpos: Pos, targs: [Type]) -> Str! {
  // Bound depth and total size before any text is built: both grow without
  // limit (size even exponentially) under unbounded generic recursion.
  var depth = 0
  var size = 1
  for t in targs {
    depth = max(depth, tdepth(c, t))
    size += tsize(c, t)
  }
  depth += 1
  for t in targs {
    if has_nested_opt(t) {
      return fail(c.diags, "E0312", "nested optional types (T??) are not supported (in an instance of '" + gname + "')", gpos, "wrap the inner optional in a struct or enum")
    }
  }
  let grow_hint = "a generic function or type must not instantiate itself with an ever-growing type"
  if size > 4000 {
    return fail(c.diags, "E0101", "generic instantiation of '" + gname + "' is too large: its type arguments have more than 4000 parts (unbounded generic recursion?)", gpos, grow_hint)
  }
  let keys: [Str] = []
  for t in targs { push(keys, tkey(t)) }
  let key = gname + "<" + join(keys, ",") + ">"
  match map_get(c.inst_keys, key) {
    some(existing) { return ok(existing) }
    none { }
  }
  if depth > 48 {
    return fail(c.diags, "E0101", "generic instantiation of '" + gname + "' is nested too deeply (unbounded generic recursion?)", gpos, grow_hint)
  }
  let base = gname + "<" + tlist(targs) + ">"
  var name = base
  var n = 2
  while map_has(c.inst_names, name) {
    name = base + "#" + Str(n)
    n += 1
  }
  map_set(c.inst_names, name, true)
  map_set(c.inst_keys, key, name)
  map_set(c.inst_depth, name, depth)
  map_set(c.inst_size, name, size)
  return ok(name)
}

fn count_instance(c: Checker, pos: Pos) -> Bool! {
  c.instances += 1
  if c.instances > 20000 { return fail(c.diags, "E0101", "too many generic instantiations (unbounded generic recursion?)", pos, "") }
  return ok(true)
}

fn fill_struct(c: Checker, info: StructInfo, d: StructDecl) -> Bool! {
  let seen: [Str] = []
  for f in d.fields {
    if contains(seen, f.name) { return fail(c.diags, "E0201", "duplicate field '" + f.name + "' in struct '" + d.name + "'", f.pos, "") }
    push(seen, f.name)
    push(info.fields, FieldInfo(name: f.name, ty: try resolve_type(c, f.ty), is_mut: f.is_mut))
  }
  return ok(true)
}

fn fill_enum(c: Checker, info: EnumInfo, d: EnumDecl) -> Bool! {
  let seen: [Str] = []
  if len(d.variants) == 0 { return fail(c.diags, "E0100", "enum '" + d.name + "' must have at least one variant", d.pos, "") }
  for v in d.variants {
    if contains(seen, v.name) { return fail(c.diags, "E0201", "duplicate variant '" + v.name + "' in enum '" + d.name + "'", v.pos, "") }
    push(seen, v.name)
    let fields: [Type] = []
    for ft in v.fields { push(fields, try resolve_type(c, ft)) }
    if len(fields) > 0 { info.plain = false }
    push(info.variants, VariantInfo(name: v.name, fields: fields))
  }
  return ok(true)
}

// Concrete struct/enum type for a generic declaration applied to type arguments.
fn inst_type(c: Checker, g: Item, targs: [Type]) -> Type! {
  add_unique(c.called_generics, item_name(g))
  match g {
    Item.Struct(d) {
      let name = try inst_name(c, d.name, d.pos, targs)
      if !map_has(c.structs, name) {
        let _ = try count_instance(c, d.pos)
        let fields: [FieldInfo] = []
        let info = StructInfo(name: name, prelude: d.prelude, fields: fields, tmpl: d.name, targs: targs)
        map_set(c.structs, name, info)
        let saved = c.tenv
        c.tenv = TEnv(names: d.tparams, types: targs)
        let r = fill_struct(c, info, d)
        c.tenv = saved
        match r {
          err(e) {
            let _ = map_remove(c.structs, name)
            return err(e)
          }
          ok(_) { }
        }
      }
      return ok(Type.Struct(name))
    }
    Item.Enum(d) {
      let name = try inst_name(c, d.name, d.pos, targs)
      if !map_has(c.enums, name) {
        let _ = try count_instance(c, d.pos)
        let variants: [VariantInfo] = []
        let info = EnumInfo(name: name, prelude: d.prelude, variants: variants, plain: true, tmpl: d.name, targs: targs)
        map_set(c.enums, name, info)
        let saved = c.tenv
        c.tenv = TEnv(names: d.tparams, types: targs)
        let r = fill_enum(c, info, d)
        c.tenv = saved
        match r {
          err(e) {
            let _ = map_remove(c.enums, name)
            return err(e)
          }
          ok(_) { }
        }
      }
      return ok(Type.Enum(name))
    }
    _ { panic("inst_type: not a generic type") }
  }
}

fn resolve_signature(c: Checker, f: FnInfo) -> Bool! {
  for p in f.decl.params { push(f.params, ParamInfo(name: p.name, ty: try resolve_type(c, p.ty), pos: p.pos)) }
  match f.decl.ret {
    some(r) { f.ret = try resolve_type(c, r) }
    none { }
  }
  let _ = try check_effects(c, f.decl.effects, f.effects)
  return ok(true)
}

// Concrete function for a generic function applied to type arguments. Its body
// is a fresh copy of the template (parsed again from the tokens) and is checked
// later like any other function.
fn inst_fn(c: Checker, g: FnDecl, targs: [Type], pos: Pos) -> FnInfo! {
  let name = try inst_name(c, g.name, g.pos, targs)
  match map_get(c.fns, name) {
    some(existing) { return ok(existing) }
    none { }
  }
  let _ = try count_instance(c, pos)
  let decl = try parse_fn_at(c.toks[g.pos.file], g.tok_start, c.diags, g.pos.file, c.mods[g.pos.file])
  decl.prelude = g.prelude
  let f = new_fn_info(name, decl, false, empty_strs(), empty_strs(), g.tparams, targs, g.name)
  for t in targs {
    if has_err(t) { f.unknown_args = true }
  }
  if !f.unknown_args { add_unique(c.called_generics, g.name) }
  let saved = c.tenv
  c.tenv = TEnv(names: g.tparams, types: targs)
  let r = resolve_signature(c, f)
  c.tenv = saved
  let _ = try r
  map_set(c.fns, name, f)
  push(c.fn_order, f)
  return ok(f)
}

// Does the type syntax mention a type parameter of `tps` that is not bound in env?
fn unbound(node: TypeNode, env: TEnv, tps: [Str]) -> Bool {
  match node {
    TypeNode.Name(name, targs, _) {
      if contains(tps, name) && !env_has(env, name) { return true }
      for a in targs {
        if unbound(a, env, tps) { return true }
      }
      return false
    }
    TypeNode.Array(elem, _) { return unbound(elem, env, tps) }
    TypeNode.Opt(inner, _) { return unbound(inner, env, tps) }
    TypeNode.Res(inner, _) { return unbound(inner, env, tps) }
    TypeNode.Fn(params, ret, _, _) {
      for p in params {
        if unbound(p, env, tps) { return true }
      }
      match ret {
        some(r) { return unbound(r, env, tps) }
        none { return false }
      }
    }
  }
}

// Binds type parameters by matching type syntax against an actual type.
fn unify(c: Checker, node: TypeNode, ty: Type, env: TEnv, tps: [Str]) {
  let k = tk(ty)
  if k == K_ERR || k == K_NEVER { return }
  match node {
    TypeNode.Name(name, targs, _) {
      if contains(tps, name) {
        if !env_has(env, name) && k != K_UNIT { env_set(env, name, ty) }
        return
      }
      if len(targs) > 0 && (k == K_STRUCT || k == K_ENUM) {
        var tmpl = ""
        var actual = empty_types()
        if k == K_STRUCT {
          match map_get(c.structs, name_of(ty)) {
            some(info) {
              tmpl = info.tmpl
              actual = info.targs
            }
            none { }
          }
        } else {
          match map_get(c.enums, name_of(ty)) {
            some(info) {
              tmpl = info.tmpl
              actual = info.targs
            }
            none { }
          }
        }
        if tmpl == name {
          for i in 0..min(len(targs), len(actual)) { unify(c, targs[i], actual[i], env, tps) }
        }
      }
    }
    TypeNode.Array(elem, _) {
      if k == K_ARRAY { unify(c, elem, inner_of(ty), env, tps) }
    }
    TypeNode.Opt(inner, _) {
      if k == K_OPT { unify(c, inner, inner_of(ty), env, tps) }
    }
    TypeNode.Res(inner, _) {
      if k == K_RES { unify(c, inner, inner_of(ty), env, tps) }
    }
    TypeNode.Fn(params, ret, _, _) {
      if k == K_FN {
        let ft = fn_of(ty)
        for i in 0..min(len(params), len(ft.params)) { unify(c, params[i], ft.params[i], env, tps) }
        match ret {
          some(r) { unify(c, r, ft.ret, env, tps) }
          none { }
        }
      }
    }
  }
}

// Type arguments implied by an expected type that is an instance of generic `gname`.
fn bind_from_want(c: Checker, gname: Str, tps: [Str], want: Type?, env: TEnv) {
  match want {
    none { }
    some(w) {
      var tmpl = ""
      var actual = empty_types()
      if tk(w) == K_STRUCT {
        match map_get(c.structs, name_of(w)) {
          some(info) {
            tmpl = info.tmpl
            actual = info.targs
          }
          none { }
        }
      } else if tk(w) == K_ENUM {
        match map_get(c.enums, name_of(w)) {
          some(info) {
            tmpl = info.tmpl
            actual = info.targs
          }
          none { }
        }
      }
      if tmpl == gname && len(tmpl) > 0 {
        for i in 0..min(len(tps), len(actual)) { env_set(env, tps[i], actual[i]) }
      }
    }
  }
}

// ---- declarations -----------------------------------------------------------

fn truncate_diags(c: Checker, n: Int) {
  while len(c.diags) > n { let _ = pop(c.diags) }
}

// Pass 1: record every top-level name.
// Is `name` declared by the prelude (a built-in function, type or constant)?
fn prelude_decl(c: Checker, name: Str) -> Bool {
  match map_get(c.fns, name) {
    some(f) { return f.prelude }
    none { }
  }
  match map_get(c.structs, name) {
    some(st) { return st.prelude }
    none { }
  }
  match map_get(c.enums, name) {
    some(en) { return en.prelude }
    none { }
  }
  match map_get(c.consts, name) {
    some(k) { return k.decl.prelude }
    none { }
  }
  match map_get(c.generics, name) {
    some(g) { return item_prelude(g) }
    none { }
  }
  return false
}

// Is `name` a function of the standard library (which a program may replace by its own)?
fn prelude_fn(c: Checker, name: Str) -> Bool {
  match map_get(c.fns, name) {
    some(f) { return f.prelude }
    none { }
  }
  return generic_kind(c, name) == G_FN && prelude_decl(c, name)
}

fn collect(c: Checker, it: Item) -> Bool! {
  let name = item_name(it)
  let pos = item_pos(it)
  var plain = name // without the module name
  let dot = find(name, ".", 0)
  if dot >= 0 { plain = substr(name, dot + 1, len(name)) }
  if !item_prelude(it) && starts_with(plain, "__") { return fail(c.diags, "E0206", "names starting with '__' are reserved for the compiler", pos, "") }
  if plain == "_" { return fail(c.diags, "E0206", "'_' cannot be used as a declaration name", pos, "") }
  var prev = global_kind(c, name)
  // a module may not redeclare what the compiler itself implements (Int, len, ...);
  // the names of the standard library are free (a module's names are qualified)
  if dot >= 0 && (is_type_name(plain) || is_poly(plain) || is_float_fn(plain)) { prev = global_kind(c, plain) }
  if len(prev) > 0 {
    var dup_hint = "choose a different name"
    if prev == "function" || prev == "constant" || prev == "struct" || prev == "enum" {
      dup_hint = "choose a different name, or keep both by importing one file as a module: import \"file.ink\" as name"
    }
    if prev == "built-in function" && (is_poly(plain) || is_float_fn(plain)) {
      dup_hint = "`" + plain + "` is implemented by the compiler itself and cannot be replaced (most other standard functions can); add a prefix, for example `heap_" + plain + "`"
    }
    return fail(c.diags, "E0201", "'" + name + "' is already defined as a " + prev, pos, dup_hint)
  }
  let tps = item_tparams(it)
  if len(tps) > 0 {
    let seen: [Str] = []
    for tp in tps {
      if contains(seen, tp) || is_type_name(tp) {
        return fail(c.diags, "E0201", "invalid type parameter name '" + tp + "'", pos, "type parameters need unique names that are not built-in types, e.g. <T, U>")
      }
      push(seen, tp)
    }
    match it {
      Item.Fn(d) {
        if d.is_pub { return fail(c.diags, "E0311", "generic function '" + name + "' cannot be 'pub'", pos, "export a non-generic wrapper function instead") }
        if name == "main" { return fail(c.diags, "E0311", "'main' cannot be generic", pos, "") }
      }
      _ { }
    }
    map_set(c.generics, name, it)
    push(c.generic_order, it)
    return ok(true)
  }
  match it {
    Item.Struct(d) {
      let fields: [FieldInfo] = []
      map_set(c.structs, name, StructInfo(name: name, prelude: d.prelude, fields: fields, tmpl: "", targs: empty_types()))
    }
    Item.Enum(d) {
      let variants: [VariantInfo] = []
      map_set(c.enums, name, EnumInfo(name: name, prelude: d.prelude, variants: variants, plain: true, tmpl: "", targs: empty_types()))
    }
    Item.Const(d) { map_set(c.consts, name, ConstInfo(name: name, decl: d, ty: Type.Err, value: none)) }
    Item.Fn(d) {
      let f = new_fn_info(name, d, false, empty_strs(), empty_strs(), empty_strs(), empty_types(), "")
      map_set(c.fns, name, f)
      push(c.fn_order, f)
    }
    Item.Import(_, _, _) { }
  }
  return ok(true)
}

fn check_const(c: Checker, info: ConstInfo) -> Bool! {
  let d = info.decl
  info.ty = try resolve_type(c, d.ty)
  let v = d.value
  var lt = Type.Err
  var value = v
  match v.kind {
    ExprKind.IntLit(_) { lt = Type.Int }
    ExprKind.FloatLit(_) { lt = Type.Float }
    ExprKind.StrLit(_) { lt = Type.Str }
    ExprKind.BoolLit(_) { lt = Type.Bool }
    ExprKind.Unary(op, inner) {
      match inner.kind {
        ExprKind.FloatLit(text) {
          if op == "-" {
            lt = Type.Float
            value = mk_expr(ExprKind.FloatLit("-" + text), v.pos)
          }
        }
        _ { }
      }
    }
    _ { }
  }
  if tk(lt) == K_ERR {
    return fail(c.diags, "E0313", "constant '" + info.name + "' must be initialized with a literal", v.pos,
      "constants accept Int, Float, Bool and Str literals; compute other values in a function")
  }
  if !same(lt, info.ty) {
    return fail(c.diags, "E0300", "constant '" + info.name + "' is declared as " + tstr(info.ty) + " but initialized with " + tstr(lt), v.pos, "")
  }
  value.ty = info.ty
  info.value = some(value)
  return ok(true)
}

// Pass 2: resolve the types in every non-generic declaration.
fn resolve_item(c: Checker, it: Item) -> Bool! {
  if len(item_tparams(it)) > 0 { return ok(true) }
  match it {
    Item.Struct(d) {
      match map_get(c.structs, d.name) {
        some(info) { return fill_struct(c, info, d) }
        none { return ok(true) }
      }
    }
    Item.Enum(d) {
      match map_get(c.enums, d.name) {
        some(info) { return fill_enum(c, info, d) }
        none { return ok(true) }
      }
    }
    Item.Const(d) {
      match map_get(c.consts, d.name) {
        some(info) { return check_const(c, info) }
        none { return ok(true) }
      }
    }
    Item.Fn(d) {
      match map_get(c.fns, d.name) {
        none { return ok(true) }
        some(f) {
          // a duplicate definition was rejected in pass 1: only the first declaration is resolved
          if f.decl.pos.line != d.pos.line || f.decl.pos.col != d.pos.col || f.decl.pos.file != d.pos.file { return ok(true) }
          var r = resolve_signature(c, f)
          match r {
            ok(_) {
              if f.name == "main" && (len(d.params) > 0 || tk(f.ret) != K_UNIT) {
                r = fail(c.diags, "E0311", "'main' must take no parameters and return nothing", d.pos, "declare it as `fn main() uses io { ... }`")
              }
            }
            err(_) { }
          }
          match r {
            ok(_) { }
            err(_) { f.broken = true }
          }
          return r
        }
      }
    }
    Item.Import(_, _, _) { return ok(true) }
  }
}
