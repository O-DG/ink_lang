// Type utilities: kinds, printing, identity, compatibility, name suggestions.
import "ast.ink"

const K_INT: Int = 1
const K_FLOAT: Int = 2
const K_BOOL: Int = 3
const K_STR: Int = 4
const K_UNIT: Int = 5
const K_NEVER: Int = 6
const K_ERR: Int = 7
const K_ARRAY: Int = 8
const K_OPT: Int = 9
const K_RES: Int = 10
const K_FN: Int = 11
const K_STRUCT: Int = 12
const K_ENUM: Int = 13

fn tk(t: Type) -> Int {
  match t {
    Type.Int { return K_INT }
    Type.Float { return K_FLOAT }
    Type.Bool { return K_BOOL }
    Type.Str { return K_STR }
    Type.Unit { return K_UNIT }
    Type.Never { return K_NEVER }
    Type.Err { return K_ERR }
    Type.Array(_) { return K_ARRAY }
    Type.Opt(_) { return K_OPT }
    Type.Res(_) { return K_RES }
    Type.Fn(_) { return K_FN }
    Type.Struct(_) { return K_STRUCT }
    Type.Enum(_) { return K_ENUM }
  }
}

// Kind of an optional expected type; 0 when there is none.
fn wk(want: Type?) -> Int {
  match want {
    some(t) { return tk(t) }
    none { return 0 }
  }
}

// Element type of an array, or content type of an optional / result.
fn inner_of(t: Type) -> Type {
  match t {
    Type.Array(e) { return e }
    Type.Opt(e) { return e }
    Type.Res(e) { return e }
    _ { panic("inner_of: not a wrapper type") }
  }
}

// Name of a struct or enum type.
fn name_of(t: Type) -> Str {
  match t {
    Type.Struct(n) { return n }
    Type.Enum(n) { return n }
    _ { return "" }
  }
}

fn fn_of(t: Type) -> FnType {
  match t {
    Type.Fn(f) { return f }
    _ { panic("fn_of: not a function type") }
  }
}

// Content type of an expected optional / result / array type, if `want` is one of kind k.
fn want_inner(want: Type?, k: Int) -> Type? {
  match want {
    some(t) {
      if tk(t) == k { return some(inner_of(t)) }
      return none
    }
    none { return none }
  }
}

fn fn_has_effects(t: Type) -> Bool {
  match t {
    Type.Fn(f) { return len(f.effects) > 0 }
    _ { return false }
  }
}

// Text of a type as written in source. Function types are parenthesized
// wherever a following `?`, `!`, `uses` or `,` could otherwise be read as
// belonging to them. (Type identity does not depend on this text: see tkey.)
fn tstr(t: Type) -> Str {
  match t {
    Type.Int { return "Int" }
    Type.Float { return "Float" }
    Type.Bool { return "Bool" }
    Type.Str { return "Str" }
    Type.Unit { return "Unit" }
    Type.Never { return "Never" }
    Type.Err { return "<error>" }
    Type.Array(e) { return "[" + tstr(e) + "]" }
    Type.Opt(e) { return tparen(e) + "?" }
    Type.Res(e) { return tparen(e) + "!" }
    Type.Fn(f) {
      var s = "fn(" + tlist(f.params) + ")"
      if tk(f.ret) != K_UNIT { s = s + " -> " + tparen(f.ret) }
      if len(f.effects) > 0 { s = s + " uses " + join(f.effects, ", ") }
      return s
    }
    Type.Struct(n) {
      let shown = tuple_shown(n)
      if len(shown) > 0 { return shown }
      return n
    }
    Type.Enum(n) { return n }
  }
}

fn tparen(t: Type) -> Str {
  if tk(t) == K_FN { return "(" + tstr(t) + ")" }
  return tstr(t)
}

// Types in a comma-separated list: a function type ending in `uses a, b` needs parentheses.
fn tlist(ts: [Type]) -> Str {
  let parts: [Str] = []
  for t in ts {
    if fn_has_effects(t) { push(parts, tparen(t)) } else { push(parts, tstr(t)) }
  }
  return join(parts, ", ")
}

// Canonical structural key of a type. Two types are the same type exactly when
// their keys are equal. Every component is explicitly delimited, and struct and
// enum names are unique, so distinct types can never share a key.
fn tkey(t: Type) -> Str {
  match t {
    Type.Int { return "#int" }
    Type.Float { return "#float" }
    Type.Bool { return "#bool" }
    Type.Str { return "#str" }
    Type.Unit { return "#unit" }
    Type.Never { return "#never" }
    Type.Err { return "#err" }
    Type.Array(e) { return "[" + tkey(e) + "]" }
    Type.Opt(e) { return "?(" + tkey(e) + ")" }
    Type.Res(e) { return "!(" + tkey(e) + ")" }
    Type.Fn(f) {
      let parts: [Str] = []
      for p in f.params { push(parts, tkey(p)) }
      return "fn(" + join(parts, ";") + ")->(" + tkey(f.ret) + ")uses{" + join(f.effects, ";") + "}"
    }
    Type.Struct(n) { return "struct@" + n }
    Type.Enum(n) { return "enum@" + n }
  }
}

// Does the type contain an optional of an optional (T??), which the language forbids?
fn has_nested_opt(t: Type) -> Bool {
  match t {
    Type.Opt(i) { return tk(i) == K_OPT || has_nested_opt(i) }
    Type.Array(e) { return has_nested_opt(e) }
    Type.Res(i) { return has_nested_opt(i) }
    Type.Fn(ft) {
      for p in ft.params {
        if has_nested_opt(p) { return true }
      }
      return has_nested_opt(ft.ret)
    }
    _ { return false }
  }
}

fn same(a: Type, b: Type) -> Bool { return tkey(a) == tkey(b) }

// True if a type contains the error type (the result of an earlier diagnostic).
fn has_err(t: Type) -> Bool { return find(tkey(t), "#err", 0) >= 0 }

fn contains(xs: [Str], x: Str) -> Bool {
  for v in xs {
    if v == x { return true }
  }
  return false
}

fn add_unique(xs: [Str], x: Str) {
  if !contains(xs, x) { push(xs, x) }
}

// A function value may be used where a function type with more effects is expected.
fn fn_compatible(from: Type, to: Type) -> Bool {
  if tk(from) != K_FN || tk(to) != K_FN { return false }
  let a = fn_of(from)
  let b = fn_of(to)
  if len(a.params) != len(b.params) { return false }
  for i in 0..len(a.params) {
    if !same(a.params[i], b.params[i]) { return false }
  }
  if !same(a.ret, b.ret) { return false }
  for e in a.effects {
    if !contains(b.effects, e) { return false }
  }
  return true
}

// May a value of type `from` be used where `to` is expected?
fn assignable(from: Type, to: Type) -> Bool {
  let fk = tk(from)
  return fk == K_ERR || tk(to) == K_ERR || fk == K_NEVER || same(from, to) || fn_compatible(from, to)
}

fn sort_strs(xs: [Str]) {
  for i in 1..len(xs) {
    let v = xs[i]
    var j = i
    while j > 0 && compare(v, xs[j - 1]) < 0 {
      xs[j] = xs[j - 1]
      j -= 1
    }
    xs[j] = v
  }
}

// ---- "did you mean" ---------------------------------------------------------

fn lower(s: Str) -> Str {
  let b = bytes(s)
  for i in 0..len(b) {
    if b[i] >= 'A' && b[i] <= 'Z' { b[i] = b[i] + 32 }
  }
  return from_bytes(b)
}

fn edit_distance(a: Str, b: Str) -> Int {
  let m = len(a)
  let n = len(b)
  var prev = [0; n + 1]
  for j in 0..n + 1 { prev[j] = j }
  for i in 1..m + 1 {
    let row = [0; n + 1]
    row[0] = i
    for j in 1..n + 1 {
      var cost = 1
      if a[i - 1] == b[j - 1] { cost = 0 }
      row[j] = min(min(prev[j] + 1, row[j - 1] + 1), prev[j - 1] + cost)
    }
    prev = row
  }
  return prev[n]
}

// The candidate most similar to name, or "" if none is close enough.
fn closest(name: Str, candidates: [Str]) -> Str {
  var best = ""
  var found = false
  var bd = 0
  let lname = lower(name)
  for c in candidates {
    if starts_with(c, "__") { continue }
    let d = edit_distance(lname, lower(c))
    if !found || d < bd {
      bd = d
      best = c
      found = true
    }
  }
  if found && bd <= max(1, len(name) / 3) { return best }
  return ""
}

// Type names from other languages.
fn type_hint(name: Str) -> Str {
  if name == "int" || name == "i32" || name == "i64" || name == "u32" || name == "u64" || name == "long" || name == "number"
    || name == "integer" || name == "usize" { return "Int" }
  if name == "float" || name == "f32" || name == "f64" || name == "double" { return "Float" }
  if name == "bool" || name == "boolean" { return "Bool" }
  if name == "string" || name == "String" || name == "str" || name == "char" { return "Str" }
  return ""
}

fn is_type_name(name: Str) -> Bool { return name == "Int" || name == "Float" || name == "Bool" || name == "Str" }
fn is_float_fn(name: Str) -> Bool { return name == "sqrt" || name == "floor" || name == "ceil" }
fn is_poly(name: Str) -> Bool {
  return name == "len" || name == "push" || name == "pop" || name == "unwrap" || name == "panic" || name == "assert"
    || name == "ok" || name == "err" || name == "exit"
}
fn is_effect(name: Str) -> Bool { return name == "io" || name == "fs" || name == "time" || name == "env" || name == "rand" || name == "net" || name == "proc" || name == "dev" || name == "ffi" }
// Built-in structs whose fields user code may read (the others are opaque).
fn is_record(name: Str) -> Bool {
  if starts_with(name, "Tuple") || starts_with(name, "__std_Tuple") { return true }
  return name == "ProcResult" || name == "__std_ProcResult" || name == "JsonField" || name == "Date" || name == "__std_Date"
}

// "(Int, Str)" for the struct Tuple2<Int, Str> that a tuple type stands for; "" for any other name.
fn tuple_shown(n: Str) -> Str {
  var rest = n
  if starts_with(rest, "__std_") { rest = substr(rest, 6, len(rest)) }
  if len(rest) < 8 || !starts_with(rest, "Tuple") || rest[6] != '<' || rest[5] < '2' || rest[5] > '4' { return "" }
  return "(" + substr(rest, 7, len(rest) - 1) + ")"
}

// Low-level intrinsics, usable only inside the built-in prelude.
struct IntrSig { params: [Type], ret: Type, effect: Str }

fn intr_sig(name: Str) -> IntrSig? {
  let i = Type.Int
  if name == "__str_new" { return some(IntrSig(params: [i], ret: Type.Str, effect: "")) }
  // threads: a closure, a cell or a holder is passed as any reference (the runtime copies objects by their layout)
  if name == "__thread_start" { return some(IntrSig(params: [Type.Err], ret: i, effect: "")) }
  if name == "__thread_wait" || name == "__thread_done" || name == "__chan_close" || name == "__chan_len" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  if name == "__chan_new" { return some(IntrSig(params: [], ret: i, effect: "")) }
  if name == "__chan_send" { return some(IntrSig(params: [i, Type.Err], ret: i, effect: "")) }
  if name == "__chan_recv" { return some(IntrSig(params: [i, i, Type.Err], ret: i, effect: "")) }
  if name == "__chan_recv_any" { return some(IntrSig(params: [i, i, i, Type.Err], ret: i, effect: "")) }
  if name == "__str_set" { return some(IntrSig(params: [Type.Str, i, i], ret: Type.Unit, effect: "")) }
  if name == "__str_copy" { return some(IntrSig(params: [Type.Str, i, Type.Str, i, i], ret: Type.Unit, effect: "")) }
  if name == "__mem8" || name == "__mem32" { return some(IntrSig(params: [i, i], ret: Type.Unit, effect: "")) }
  if name == "__load8" || name == "__load32" || name == "__load64" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  if name == "__f64_bits" { return some(IntrSig(params: [Type.Float], ret: i, effect: "")) }
  if name == "__f64_from_bits" { return some(IntrSig(params: [i], ret: Type.Float, effect: "")) }
  if name == "__fd_write" || name == "__fd_read" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "io")) }
  if name == "__clock" || name == "__wall" || name == "__sleep" { return some(IntrSig(params: [i], ret: i, effect: "time")) }
  if name == "__file_remove" { return some(IntrSig(params: [i, i], ret: i, effect: "fs")) }
  if name == "__file_op" { return some(IntrSig(params: [i, i, i, i, i], ret: i, effect: "fs")) }
  if name == "__dir_entry" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "fs")) }
  if name == "__append_ok" { return some(IntrSig(params: [i], ret: i, effect: "fs")) }
  if name == "__ffd_write" || name == "__ffd_read" || name == "__path_open" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "fs")) }
  if name == "__fd_close" { return some(IntrSig(params: [i], ret: i, effect: "fs")) }
  if name == "__args_sizes" || name == "__args_get" { return some(IntrSig(params: [i, i], ret: i, effect: "env")) }
  if name == "__random" { return some(IntrSig(params: [i, i], ret: i, effect: "rand")) }
  if name == "__net_connect" || name == "__net_recv" || name == "__net_send" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "net")) }
  if name == "__net_now" { return some(IntrSig(params: [], ret: i, effect: "net")) }
  if name == "__net_close" || name == "__net_port" || name == "__net_unlisten" { return some(IntrSig(params: [i], ret: i, effect: "net")) }
  if name == "__net_listen" || name == "__net_poll" { return some(IntrSig(params: [i, i, i], ret: i, effect: "net")) }
  if name == "__net_accept" || name == "__net_peer" { return some(IntrSig(params: [i, i], ret: i, effect: "net")) }
  if name == "__dev_open" || name == "__dev_serial" { return some(IntrSig(params: [i, i], ret: i, effect: "dev")) }
  if name == "__dev_close" || name == "__dev_ms" { return some(IntrSig(params: [i], ret: i, effect: "dev")) }
  if name == "__dev_read" || name == "__dev_write" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "dev")) }
  if name == "__ffi_open" { return some(IntrSig(params: [i, i], ret: i, effect: "ffi")) }
  if name == "__ffi_alloc" || name == "__ffi_free" { return some(IntrSig(params: [i], ret: i, effect: "ffi")) }
  if name == "__ffi_call" || name == "__ffi_copy" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "ffi")) }
  if name == "__mem_stat" { return some(IntrSig(params: [i], ret: i, effect: "env")) }
  if name == "__env_get" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "env")) }
  if name == "__proc_wait" { return some(IntrSig(params: [i, i, i], ret: i, effect: "proc")) }
  if name == "__proc_open" || name == "__pfd_close" { return some(IntrSig(params: [i], ret: i, effect: "proc")) }
  if name == "__proc_run" || name == "__pfd_read" || name == "__pfd_write" { return some(IntrSig(params: [i, i, i, i], ret: i, effect: "proc")) }
  // the native back end's runtime (lib/native.ink): a Linux system call, a Windows API
  // function (by its number in the runtime's import list), the address of scratch memory,
  // the build flags (1: no file sandbox), and 64-bit stores into scratch memory
  if name == "__sys" { return some(IntrSig(params: [i, i, i, i, i, i, i], ret: i, effect: "")) }
  if name == "__win" { return some(IntrSig(params: [i, i, i, i, i, i, i, i, i, i, i], ret: i, effect: "")) }
  if name == "__mem_addr" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  // the address of a string's bytes (the native collector never moves objects)
  if name == "__str_addr" { return some(IntrSig(params: [Type.Str], ret: i, effect: "")) }
  if name == "__native_flags" || name == "__heap_bytes" || name == "__argv_block" { return some(IntrSig(params: [], ret: i, effect: "")) }
  if name == "__mem64" { return some(IntrSig(params: [i, i], ret: Type.Unit, effect: "")) }
  if name == "__peek8" || name == "__peek32" || name == "__peek64" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  // raw stores, and a zeroed region of the native runtime for tables (connections, ...)
  if name == "__poke8" || name == "__poke32" || name == "__poke64" { return some(IntrSig(params: [i, i], ret: Type.Unit, effect: "")) }
  if name == "__state_addr" { return some(IntrSig(params: [], ret: i, effect: "")) }
  // a call of a C function at an address with 8 integer arguments (the system's calling convention)
  if name == "__dl_sym" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  // threads of the native back end: the runtime's lock and condition, starting a thread
  // (its context block), giving its heap back, freeing a copy
  if name == "__lock" || name == "__unlock" || name == "__wake" { return some(IntrSig(params: [], ret: i, effect: "")) }
  if name == "__wait" || name == "__spawn" || name == "__release_pages" || name == "__blob_free" { return some(IntrSig(params: [i], ret: i, effect: "")) }
  if name == "__call_ptr" { return some(IntrSig(params: [i, i, i, i, i, i, i, i, i], ret: i, effect: "")) }
  return none
}
