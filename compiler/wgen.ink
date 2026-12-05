// WebAssembly (GC) code generator.
//
//  * No linear-memory data structures: every Ink value is either a number or a
//    WebAssembly GC reference, so memory safety is enforced twice: by the Ink
//    checker and again by the validator of the engine that runs the module.
//  * One 64 KiB linear memory page is used only as a scratch buffer for host
//    I/O (WASI iovecs) and for panic messages.
//  * Runtime errors detected by Ink call $trap(kind, line), so the host can
//    report what failed and where.
//  * Checked arithmetic is made cheap by an interval analysis, sign-based
//    overflow checks and hoisting of loop-invariant checked expressions.
import "check_body.ink"
import "cgen.ink"
import "strtod.ink"

const W_I32: Int = 127
const W_I64: Int = 126
const W_F64: Int = 124
const MIN_I64: Int = -9223372036854775808
const MAX_I64: Int = 9223372036854775807

struct WFunc { name: Str, ftype: Int, gc_type: Int, locals: [[Int]], body: [Int] }
struct WImport { name: Str, ftype: Int }
struct WGlobal { vtype: [Int], heap: [Int], init: [Int] }

struct WGen {
  ck: Checker
  gc_types: [[Int]]             // encoded GC types (one recursion group)
  type_cache: Map<Int>
  func_types: [[Int]]
  func_type_keys: Map<Int>
  imports: [WImport]
  import_idx: Map<Int>
  funcs: [WFunc]
  fn_index: Map<Int>
  helper_idx: Map<Int>
  const_globals: [WGlobal]      // immutable heap constants, allocated once by the start function
  const_keys: Map<Int>
  data_segs: [Str]
  func_refs: [Int]              // functions referenced by ref.func
  intr: [Str]
  var lambda_count: Int
  var data_len: Int             // all string literals share one passive data segment
  var too_big: Str              // name of a function with more locals than engines accept
  native: Bool                  // for the native back end: host intrinsics call lib/native.ink
  calls: [Str],                 // native: calls between functions of the program (function name)
  call_at: [Int]                //   and, for each, the offset of the call in the body and its location
}

// State for one function being generated.
struct WFn {
  g: WGen
  f: FnInfo
  c: [Int]                      // body bytes
  extra: [[Int]]                // wasm types of the non-parameter locals
  lmap: [Int]                   // Ink local id -> wasm local index
  n_wasm_params: Int
  env_type: Int                 // closure type of an anonymous function, or -1
  lr_has: [Bool]                // value range of immutable Int locals
  lr_lo: [Int]
  lr_hi: [Int]
  loop_brk: [Int]
  loop_cont: [Int]
  var x: Int                    // shared i64 scratch locals (-1 until needed)
  var y: Int
  var r: Int
  var depth: Int
  var fast: Bool                // generating the unchecked version of a loop (loop versioning)
  fast_data: [Int]              // per candidate access (Expr.fx): the local holding the array's elements,
  fast_base: [Int]              // and the local holding k of xs[k + j] (-1 for xs[j])
  fast_var: [Int]               // and the loop variable j
}

// ---- encoding helpers ---------------------------------------------------------

fn uleb(n: Int) -> [Int] {
  let out: [Int] = []
  var v = n
  while true {
    var b = v & 127
    v = v >> 7
    if v != 0 { b = b | 128 }
    push(out, b)
    if v == 0 { return out }
  }
}

fn sleb(n: Int) -> [Int] {
  let out: [Int] = []
  var v = n
  while true {
    let b = v & 127
    v = v >> 7
    if (v == 0 && (b & 64) == 0) || (v == -1 && (b & 64) != 0) {
      push(out, b)
      return out
    }
    push(out, b | 128)
  }
}

fn append(dst: [Int], src: [Int]) {
  for b in src { push(dst, b) }
}

fn append_str(dst: [Int], s: Str) {
  for i in 0..len(s) { push(dst, s[i]) }
}

// Length-prefixed name.
fn wname(s: Str) -> [Int] {
  let out = uleb(len(s))
  append_str(out, s)
  return out
}

fn section(id: Int, content: [Int]) -> [Int] {
  let out = [id]
  append(out, uleb(len(content)))
  append(out, content)
  return out
}

fn f64_bytes(bits: Int) -> [Int] {
  let out: [Int] = []
  var v = bits
  for i in 0..8 {
    push(out, v & 255)
    v = v >> 8
  }
  return out
}

fn ints_key(v: [Int], sep: Str) -> Str {
  let parts: [Str] = []
  for b in v { push(parts, Str(b)) }
  return join(parts, sep)
}

fn ref_type(idx: Int) -> [Int] {
  let out = [99]
  append(out, sleb(idx))
  return out
}

// ---- types ------------------------------------------------------------------

fn w_plain(g: WGen, t: Type) -> Bool {
  match t {
    Type.Enum(n) { return unwrap(map_get(g.ck.enums, n)).plain }
    _ { return false }
  }
}

fn w_is_ref(g: WGen, t: Type) -> Bool {
  let k = tk(t)
  return k == K_STR || k == K_ARRAY || k == K_STRUCT || k == K_RES || k == K_FN || (k == K_ENUM && !w_plain(g, t))
}

fn vkey(g: WGen, t: Type) -> Str { return ints_key(vt(g, t), ",") }

// Array element storage: Bool arrays are packed to one byte per element.
fn skey(g: WGen, elem: Type) -> Str {
  if tk(elem) == K_BOOL { return "i8" }
  return vkey(g, elem)
}

fn get_op(elem: Type) -> Int {
  if tk(elem) == K_BOOL { return 13 } // array.get_u
  return 11                           // array.get
}

// Reserves the next GC type index under `key`; the caller fills gc_types[idx].
fn reserve_type(g: WGen, key: Str) -> Int {
  let idx = len(g.gc_types)
  let placeholder: [Int] = []
  push(g.gc_types, placeholder)
  map_set(g.type_cache, key, idx)
  return idx
}

fn array_idx(g: WGen, elem: Type) -> Int {
  let key = "arr:" + skey(g, elem)
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let idx = reserve_type(g, key)
  let bytes = [94]
  if tk(elem) == K_BOOL { push(bytes, 120) } else { append(bytes, vt(g, elem)) }
  push(bytes, 1)
  g.gc_types[idx] = bytes
  return idx
}

fn list_idx(g: WGen, elem: Type) -> Int {
  let key = "list:" + skey(g, elem)
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let idx = reserve_type(g, key)
  let bytes = [95, 2]
  append(bytes, ref_type(array_idx(g, elem)))
  push(bytes, 1)
  push(bytes, W_I32)
  push(bytes, 1)
  g.gc_types[idx] = bytes
  return idx
}

fn struct_idx(g: WGen, sname: Str) -> Int {
  let key = "struct:" + sname
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let idx = reserve_type(g, key)
  let st = unwrap(map_get(g.ck.structs, sname))
  let bytes = [95]
  append(bytes, uleb(len(st.fields)))
  for f in st.fields {
    append(bytes, vt(g, f.ty))
    if f.is_mut { push(bytes, 1) } else { push(bytes, 0) }
  }
  g.gc_types[idx] = bytes
  return idx
}

fn enum_base(g: WGen, ename: Str) -> Int {
  let key = "enum:" + ename
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let en = unwrap(map_get(g.ck.enums, ename))
  let base = len(g.gc_types)
  map_set(g.type_cache, key, base)
  push(g.gc_types, [80, 0, 95, 1, W_I32, 0]) // (sub (struct (field i32)))
  for i in 0..len(en.variants) {
    let placeholder: [Int] = []
    map_set(g.type_cache, "variant:" + ename + ":" + Str(i), base + 1 + i)
    push(g.gc_types, placeholder)
  }
  for i in 0..len(en.variants) {
    let v = en.variants[i]
    let bytes = [79, 1]
    append(bytes, uleb(base))
    push(bytes, 95)
    append(bytes, uleb(len(v.fields) + 1))
    push(bytes, W_I32)
    push(bytes, 0)
    for ft in v.fields {
      append(bytes, vt(g, ft))
      push(bytes, 0)
    }
    g.gc_types[base + 1 + i] = bytes
  }
  return base
}

fn variant_idx(g: WGen, ename: Str, tag: Int) -> Int {
  let _ = enum_base(g, ename)
  return unwrap(map_get(g.type_cache, "variant:" + ename + ":" + Str(tag)))
}

// T! is (struct (field err (ref null $str)) (field val T)); err == null means ok.
fn res_idx(g: WGen, inner: Type) -> Int {
  let key = "res:" + vkey(g, inner)
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let idx = reserve_type(g, key)
  let bytes = [95, 2]
  append(bytes, ref_type(0))
  push(bytes, 0)
  append(bytes, vt(g, inner))
  push(bytes, 0)
  g.gc_types[idx] = bytes
  return idx
}

// Function values are closures: (struct (field code (ref $ft)) captures...), where
// $ft = (func (param closure) params... (result ...)). One pair of types per
// signature; the function type index is always base + 1.
fn clos_base(g: WGen, ft: FnType) -> Int {
  let pkeys: [Str] = []
  for p in ft.params { push(pkeys, vkey(g, p)) }
  var rkey = ""
  if tk(ft.ret) != K_UNIT { rkey = vkey(g, ft.ret) }
  let key = "clos:" + join(pkeys, ";") + ">" + rkey
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let base = len(g.gc_types)
  map_set(g.type_cache, key, base)
  let base_bytes = [80, 0, 95, 1]
  append(base_bytes, ref_type(base + 1))
  push(base_bytes, 0)
  push(g.gc_types, base_bytes)
  let placeholder: [Int] = []
  push(g.gc_types, placeholder)
  let params = ref_type(base)
  for p in ft.params { append(params, vt(g, p)) }
  let results: [Int] = []
  var nres = 0
  if tk(ft.ret) != K_UNIT {
    append(results, vt(g, ft.ret))
    nres = 1
  }
  let bytes = [96]
  append(bytes, uleb(len(ft.params) + 1))
  append(bytes, params)
  append(bytes, uleb(nres))
  append(bytes, results)
  g.gc_types[base + 1] = bytes
  return base
}

fn box_idx(g: WGen, inner: Type) -> Int {
  let v = vt(g, inner)
  let key = "box:" + Str(v[0])
  match map_get(g.type_cache, key) {
    some(i) { return i }
    none { }
  }
  let idx = reserve_type(g, key)
  let bytes = [95, 1]
  append(bytes, v)
  push(bytes, 0)
  g.gc_types[idx] = bytes
  return idx
}

// Ink type -> wasm value type bytes.
fn vt(g: WGen, t: Type) -> [Int] {
  match t {
    Type.Int { return [W_I64] }
    Type.Float { return [W_F64] }
    Type.Bool { return [W_I32] }
    Type.Str { return ref_type(0) }
    Type.Array(elem) { return ref_type(list_idx(g, elem)) }
    Type.Struct(n) { return ref_type(struct_idx(g, n)) }
    Type.Enum(n) {
      if w_plain(g, t) { return [W_I32] }
      return ref_type(enum_base(g, n))
    }
    Type.Opt(inner) {
      if w_is_ref(g, inner) { return vt(g, inner) }
      return ref_type(box_idx(g, inner))
    }
    Type.Res(inner) { return ref_type(res_idx(g, inner)) }
    Type.Fn(ft) { return ref_type(clos_base(g, ft)) }
    _ { panic("wgen: no wasm type for " + tstr(t)) }
  }
}

// Heap type bytes of a reference type.
fn heap_idx(g: WGen, t: Type) -> [Int] {
  let v = vt(g, t)
  let out: [Int] = []
  for i in 1..len(v) { push(out, v[i]) }
  return out
}

fn ftype(g: WGen, params: [[Int]], results: [[Int]]) -> Int {
  let pk: [Str] = []
  for p in params { push(pk, ints_key(p, ".")) }
  let rk: [Str] = []
  for p in results { push(rk, ints_key(p, ".")) }
  let key = join(pk, ",") + ">" + join(rk, ",")
  match map_get(g.func_type_keys, key) {
    some(i) { return i }
    none { }
  }
  let bytes = [96]
  append(bytes, uleb(len(params)))
  for p in params { append(bytes, p) }
  append(bytes, uleb(len(results)))
  for p in results { append(bytes, p) }
  push(g.func_types, bytes)
  map_set(g.func_type_keys, key, len(g.func_types) - 1)
  return len(g.func_types) - 1
}

// ---- helper functions, globals and data ---------------------------------------

fn placeholder_func() -> WFunc {
  let locals: [[Int]] = []
  let body: [Int] = []
  return WFunc(name: "", ftype: -1, gc_type: -1, locals: locals, body: body)
}

// Index of the helper function `key`, reserving a slot if it is new (-1 - idx if new).
fn helper_slot(g: WGen, key: Str) -> Int {
  match map_get(g.helper_idx, key) {
    some(i) { return i }
    none { }
  }
  let idx = len(g.imports) + len(g.funcs)
  map_set(g.helper_idx, key, idx)
  push(g.funcs, placeholder_func())
  return -1 - idx
}

fn set_func(g: WGen, idx: Int, f: WFunc) { g.funcs[idx - len(g.imports)] = f }

fn no_locals() -> [[Int]] {
  let l: [[Int]] = []
  return l
}

fn trap_fn(g: WGen) -> Int {
  let slot = helper_slot(g, "trap")
  if slot >= 0 { return slot }
  let idx = -1 - slot
  let t = ftype(g, [[W_I32], [W_I32]], no_locals())
  set_func(g, idx, WFunc(name: "__trap", ftype: t, gc_type: -1, locals: no_locals(), body: [32, 0, 36, 0, 32, 1, 4, 64, 32, 1, 36, 1, 11, 0, 11]))
  return idx
}

fn mul_slow_fn(g: WGen) -> Int {
  let slot = helper_slot(g, "mul_slow")
  if slot >= 0 { return slot }
  let idx = -1 - slot
  let t = trap_fn(g)
  // (x, y, line) -> x*y, trapping on overflow. local 3 = r
  let b = [32, 0, 80, 4, 64, 66, 0, 15, 11]                 // if x == 0 return 0
  append(b, [32, 0, 32, 1, 126, 33, 3])                     // r = x * y
  append(b, [32, 0, 66, 127, 81, 4, 64])                    // if x == -1
  append(b, [32, 1, 66])
  append(b, sleb(MIN_I64))
  append(b, [81, 4, 64, 65, 1, 32, 2, 16])                  //   if y == MIN trap
  append(b, uleb(t))
  append(b, [0, 11])
  append(b, [32, 3, 15, 11])                                //   return r
  append(b, [32, 3, 32, 0, 127, 32, 1, 82, 4, 64, 65, 1, 32, 2, 16]) // if r / x != y trap
  append(b, uleb(t))
  append(b, [0, 11])
  append(b, [32, 3, 11])
  let ty = ftype(g, [[W_I64], [W_I64], [W_I32]], [[W_I64]])
  set_func(g, idx, WFunc(name: "__mul_checked", ftype: ty, gc_type: -1, locals: [[W_I64]], body: b))
  return idx
}

// (x, y) -> 1 if x*y overflows, else 0. Never traps.
fn mul_ovf_fn(g: WGen) -> Int {
  let slot = helper_slot(g, "mul_ovf")
  if slot >= 0 { return slot }
  let idx = -1 - slot
  let ty = ftype(g, [[W_I64], [W_I64]], [[W_I32]])
  let b = [32, 0, 80, 4, 64, 65, 0, 15, 11, 32, 0, 66, 127, 81, 4, 64, 32, 1, 66]
  append(b, sleb(MIN_I64))
  append(b, [81, 15, 11, 32, 0, 32, 1, 126, 32, 0, 127, 32, 1, 82, 11])
  set_func(g, idx, WFunc(name: "__mul_overflows", ftype: ty, gc_type: -1, locals: no_locals(), body: b))
  return idx
}

fn push_fn(g: WGen, elem: Type) -> Int {
  let slot = helper_slot(g, "push:" + skey(g, elem))
  if slot >= 0 { return slot }
  let idx = -1 - slot
  let lt = list_idx(g, elem)
  let at = array_idx(g, elem)
  let l = uleb(lt)
  let a = uleb(at)
  // params: 0 = list, 1 = value; locals: 2 = len (i32), 3 = new array
  let b = [32, 0, 251, 2]
  append(b, l)
  append(b, [1, 33, 2])                                     // len = list.len
  append(b, [32, 2, 32, 0, 251, 2])
  append(b, l)
  append(b, [0, 251, 15, 70, 4, 64])                        // if len == cap
  append(b, [32, 2, 65])
  append(b, sleb(1073741808))
  append(b, [75, 4, 64, 65, 8, 65, 0, 16])
  append(b, uleb(trap_fn(g)))
  append(b, [0, 11])                                        // too large
  append(b, [32, 2, 65, 1, 116, 65, 4, 106, 251, 7])
  append(b, a)
  append(b, [33, 3])                                        // new = array.new_default(len*2+4)
  append(b, [32, 3, 65, 0, 32, 0, 251, 2])
  append(b, l)
  append(b, [0, 65, 0, 32, 2, 251, 17])
  append(b, a)
  append(b, a)                                              // array.copy
  append(b, [32, 0, 32, 3, 251, 5])
  append(b, l)
  append(b, [0])                                            // list.data = new
  append(b, [11])
  append(b, [32, 0, 251, 2])
  append(b, l)
  append(b, [0, 32, 2, 32, 1, 251, 14])
  append(b, a)                                              // data[len] = v
  append(b, [32, 0, 32, 2, 65, 1, 106, 251, 5])
  append(b, l)
  append(b, [1])                                            // list.len = len + 1
  append(b, [11])
  let ty = ftype(g, [vt(g, Type.Array(elem)), vt(g, elem)], no_locals())
  set_func(g, idx, WFunc(name: "__push", ftype: ty, gc_type: -1, locals: [[W_I32], ref_type(at)], body: b))
  return idx
}

fn pop_fn(g: WGen, elem: Type) -> Int {
  let slot = helper_slot(g, "pop:" + skey(g, elem))
  if slot >= 0 { return slot }
  let idx = -1 - slot
  let lt = list_idx(g, elem)
  let at = array_idx(g, elem)
  let l = uleb(lt)
  let a = uleb(at)
  // params: 0 = list, 1 = line; locals: 2 = len
  let b = [32, 0, 251, 2]
  append(b, l)
  append(b, [1, 34, 2, 69, 4, 64, 65, 4, 32, 1, 16])
  append(b, uleb(trap_fn(g)))
  append(b, [0, 11])
  append(b, [32, 0, 32, 2, 65, 1, 107, 34, 2, 251, 5])
  append(b, l)
  append(b, [1])                                            // list.len = --len
  append(b, [32, 0, 251, 2])
  append(b, l)
  append(b, [0, 32, 2, 251, get_op(elem)])
  append(b, a)                                              // data[len]
  append(b, [11])
  let ty = ftype(g, [vt(g, Type.Array(elem)), [W_I32]], [vt(g, elem)])
  set_func(g, idx, WFunc(name: "__pop", ftype: ty, gc_type: -1, locals: [[W_I32]], body: b))
  return idx
}

// Index of the global holding constant `key`, or -1 if it has to be created.
fn const_lookup(g: WGen, key: Str) -> Int { return map_get(g.const_keys, key) ?? -1 }

fn const_add(g: WGen, key: Str, cg: WGlobal) -> Int {
  push(g.const_globals, cg)
  let idx = 2 + len(g.const_globals) - 1
  map_set(g.const_keys, key, idx)
  return idx
}

fn str_global(g: WGen, s: Str) -> Int {
  let key = "s:" + s
  let found = const_lookup(g, key)
  if found >= 0 { return found }
  push(g.data_segs, s)
  let init = [65]
  append(init, sleb(g.data_len))
  push(init, 65)
  append(init, sleb(len(s)))
  append(init, [251, 9, 0, 0])
  g.data_len += len(s)
  return const_add(g, key, WGlobal(vtype: ref_type(0), heap: sleb(0), init: init))
}

fn variant_global(g: WGen, ename: Str, tag: Int) -> Int {
  let key = "v:" + ename + ":" + Str(tag)
  let found = const_lookup(g, key)
  if found >= 0 { return found }
  let base = enum_base(g, ename)
  let init = [65]
  append(init, sleb(tag))
  append(init, [251, 0])
  append(init, uleb(variant_idx(g, ename, tag)))
  return const_add(g, key, WGlobal(vtype: ref_type(base), heap: sleb(base), init: init))
}

// A named function used as a value: a shared closure whose code forwards to the function.
fn fn_ref_global(g: WGen, fname: Str) -> Int {
  let key = "fnref:" + fname
  let found = const_lookup(g, key)
  if found >= 0 { return found }
  let f = unwrap(map_get(g.ck.fns, fname))
  let ptypes: [Type] = []
  for p in f.params { push(ptypes, p.ty) }
  let base = clos_base(g, FnType(params: ptypes, ret: f.ret, effects: empty_strs()))
  var widx = helper_slot(g, "fnwrap:" + fname)
  if widx < 0 {
    widx = -1 - widx
    let b: [Int] = []
    for i in 0..len(f.params) {
      push(b, 32)
      append(b, uleb(i + 1))
    }
    push(b, 16)
    append(b, uleb(unwrap(map_get(g.fn_index, fname))))
    push(b, 11)
    set_func(g, widx, WFunc(name: fname + ".ref", ftype: -1, gc_type: base + 1, locals: no_locals(), body: b))
  }
  add_func_ref(g, widx)
  let init = [210]
  append(init, uleb(widx))
  append(init, [251, 0])
  append(init, uleb(base))
  return const_add(g, key, WGlobal(vtype: ref_type(base), heap: sleb(base), init: init))
}

fn add_func_ref(g: WGen, idx: Int) {
  for i in g.func_refs {
    if i == idx { return }
  }
  push(g.func_refs, idx)
}

// ---- emitting instructions ----------------------------------------------------

fn op1(w: WFn, a: Int) { push(w.c, a) }
fn op2(w: WFn, a: Int, b: Int) {
  push(w.c, a)
  push(w.c, b)
}
fn op3(w: WFn, a: Int, b: Int, d: Int) {
  push(w.c, a)
  push(w.c, b)
  push(w.c, d)
}
fn wu(w: WFn, n: Int) { append(w.c, uleb(n)) }
fn lget(w: WFn, i: Int) {
  push(w.c, 32)
  wu(w, i)
}
fn lset(w: WFn, i: Int) {
  push(w.c, 33)
  wu(w, i)
}
fn ltee(w: WFn, i: Int) {
  push(w.c, 34)
  wu(w, i)
}
fn i32c(w: WFn, n: Int) {
  push(w.c, 65)
  append(w.c, sleb(n))
}
fn i64c(w: WFn, n: Int) {
  push(w.c, 66)
  append(w.c, sleb(n))
}
fn call_idx(w: WFn, i: Int) {
  push(w.c, 16)
  wu(w, i)
}
fn gc0(w: WFn, code: Int) { op2(w, 251, code) }
fn gc1(w: WFn, code: Int, a: Int) {
  op2(w, 251, code)
  wu(w, a)
}
fn gc2(w: WFn, code: Int, a: Int, b: Int) {
  op2(w, 251, code)
  wu(w, a)
  wu(w, b)
}
fn wtrap(w: WFn, kind: Int, line: Int) {
  i32c(w, kind)
  i32c(w, line)
  call_idx(w, trap_fn(w.g))
  push(w.c, 0)
}
fn if_trap(w: WFn, kind: Int, line: Int) {
  op2(w, 4, 64)
  wtrap(w, kind, line)
  op1(w, 11)
}
fn call_fn(w: WFn, fname: Str) { call_idx(w, unwrap(map_get(w.g.fn_index, fname))) }

fn wtmp(w: WFn, v: [Int]) -> Int {
  push(w.extra, v)
  return w.n_wasm_params + len(w.extra) - 1
}

fn xyz(w: WFn) {
  if w.x < 0 {
    w.x = wtmp(w, [W_I64])
    w.y = wtmp(w, [W_I64])
    w.r = wtmp(w, [W_I64])
  }
}

// Trap location: line in the low 20 bits, source file index above. Prelude internals report 0.
fn wloc(w: WFn, pos: Pos) -> Int {
  if w.f.prelude { return 0 }
  return min(pos.line, 1048575) + max(pos.file - 1, 0) * 1048576
}

// Pushes the zero/null value of a wasm value type (the unused half of a result).
fn default_value(w: WFn, v: [Int]) {
  if v[0] == W_I64 {
    i64c(w, 0)
  } else if v[0] == W_F64 {
    op1(w, 68)
    append(w.c, f64_bytes(0))
  } else if v[0] == W_I32 {
    i32c(w, 0)
  } else {
    op1(w, 208)
    for i in 1..len(v) { push(w.c, v[i]) }
  }
}

// ---- interval analysis --------------------------------------------------------
// rng(e) is true when the value of Int expression e is statically known to lie
// in [e.rlo, e.rhi]. It is used to drop overflow / division checks that can
// never fire.

fn add_fits(a: Int, b: Int) -> Int? {
  let s = a +% b
  if ((a ^ s) & (b ^ s)) < 0 { return none }
  return some(s)
}

fn sub_fits(a: Int, b: Int) -> Int? {
  let s = a -% b
  if ((a ^ b) & (a ^ s)) < 0 { return none }
  return some(s)
}

fn mul_fits(a: Int, b: Int) -> Int? {
  if a == 0 || b == 0 { return some(0) }
  if (a == -1 && b == MIN_I64) || (b == -1 && a == MIN_I64) { return none }
  let p = a *% b
  if p / b != a { return none }
  return some(p)
}

fn set_rng(e: Expr, lo: Int, hi: Int) -> Bool {
  e.rng = 2
  e.rlo = lo
  e.rhi = hi
  return true
}

fn rng(w: WFn, e: Expr) -> Bool {
  if e.rng == 0 {
    e.rng = 1
    let _ = rng1(w, e)
  }
  return e.rng == 2
}

fn rng1(w: WFn, e: Expr) -> Bool {
  match e.kind {
    ExprKind.IntLit(v) { return set_rng(e, v, v) }
    ExprKind.Ident(_) {
      if e.sym == SYM_LOCAL {
        if w.lr_has[e.num] { return set_rng(e, w.lr_lo[e.num], w.lr_hi[e.num]) }
        return false
      }
      if e.sym == SYM_CONST {
        let cv = unwrap(unwrap(map_get(w.g.ck.consts, e.ref)).value)
        if rng(w, cv) { return set_rng(e, cv.rlo, cv.rhi) }
      }
      return false
    }
    ExprKind.Index(base, _) {
      if tk(base.ty) == K_STR { return set_rng(e, 0, 255) }
      return false
    }
    ExprKind.Call(_, _) {
      if e.ck == CK_BUILTIN && e.ref == "len" { return set_rng(e, 0, 2147483647) }
      return false
    }
    ExprKind.Unary(op, inner) {
      if op != "-" || tk(e.ty) != K_INT { return false }
      if rng(w, inner) && inner.rlo > MIN_I64 { return set_rng(e, 0 - inner.rhi, 0 - inner.rlo) }
      return false
    }
    ExprKind.Binary(op, l, r) {
      if tk(e.oty) != K_INT { return false }
      let ka = rng(w, l)
      let kb = rng(w, r)
      if op == "+" || op == "-" || op == "*" {
        if !ka || !kb { return false }
        if op == "+" {
          match add_fits(l.rlo, r.rlo) {
            none { return false }
            some(lo) {
              match add_fits(l.rhi, r.rhi) {
                none { return false }
                some(hi) { return set_rng(e, lo, hi) }
              }
            }
          }
        }
        if op == "-" {
          match sub_fits(l.rlo, r.rhi) {
            none { return false }
            some(lo) {
              match sub_fits(l.rhi, r.rlo) {
                none { return false }
                some(hi) { return set_rng(e, lo, hi) }
              }
            }
          }
        }
        let corners = [mul_fits(l.rlo, r.rlo), mul_fits(l.rlo, r.rhi), mul_fits(l.rhi, r.rlo), mul_fits(l.rhi, r.rhi)]
        var lo = 0
        var hi = 0
        var first = true
        for cnr in corners {
          match cnr {
            none { return false }
            some(p) {
              if first || p < lo { lo = p }
              if first || p > hi { hi = p }
              first = false
            }
          }
        }
        return set_rng(e, lo, hi)
      }
      if op == "&" {
        var found = false
        var hi = 0
        if ka && l.rlo >= 0 {
          hi = l.rhi
          found = true
        }
        if kb && r.rlo >= 0 {
          if !found || r.rhi < hi { hi = r.rhi }
          found = true
        }
        if found { return set_rng(e, 0, hi) }
        return false
      }
      if op == "%" {
        if !kb || (r.rlo <= 0 && r.rhi >= 0) { return false }
        // m = max(|lo|, |hi|) - 1, computed without overflowing on MIN
        var m = MAX_I64
        if r.rlo != MIN_I64 {
          var alo = r.rlo
          if alo < 0 { alo = 0 - alo }
          var ahi = r.rhi
          if ahi < 0 { ahi = 0 - ahi }
          m = max(alo, ahi) - 1
        }
        var lo = 0 - m
        if ka && l.rlo >= 0 { lo = 0 }
        var hi = m
        if ka && l.rhi <= 0 { hi = 0 }
        return set_rng(e, lo, hi)
      }
      if op == "/" {
        if !kb || r.rlo != r.rhi || r.rlo <= 0 { return false }
        if ka { return set_rng(e, l.rlo / r.rlo, l.rhi / r.rlo) }
        return set_rng(e, MIN_I64 / r.rlo, MAX_I64 / r.rlo)
      }
      if op == ">>" {
        if !kb || r.rlo != r.rhi || r.rlo < 0 || r.rlo > 63 { return false }
        if ka { return set_rng(e, l.rlo >> r.rlo, l.rhi >> r.rlo) }
        return set_rng(e, MIN_I64 >> r.rlo, MAX_I64 >> r.rlo)
      }
      return false
    }
    _ { return false }
  }
}

// ---- checked arithmetic -------------------------------------------------------

// The native back end reads its module without a validator, so for it a checked Int
// operation is one instruction of its own (opcode 0xC5 add, 0xC6 sub, 0xC7 mul, then the
// location): the translator makes it the machine's add / imul and a jump on overflow.
fn native_checked(w: WFn, opc: Str, line: Int) {
  if opc == "+" { op1(w, 197) } else if opc == "-" { op1(w, 198) } else { op1(w, 199) }
  wu(w, line)
}

fn arith(w: WFn, opc: Str, l: fn(), r: fn(), line: Int) {
  if w.g.native {
    l()
    r()
    native_checked(w, opc, line)
    return
  }
  xyz(w)
  l()
  r()
  if opc == "*" {
    lset(w, w.y)
    lset(w, w.x)
    // fast path: both operands fit in 32 bits (signed) -> the product cannot overflow
    lget(w, w.x)
    i64c(w, 2147483648)
    op1(w, 124)
    lget(w, w.y)
    i64c(w, 2147483648)
    op1(w, 124)
    op1(w, 132)
    i64c(w, 32)
    op2(w, 136, 80)
    op2(w, 4, W_I64)
    lget(w, w.x)
    lget(w, w.y)
    op1(w, 126)
    op1(w, 5)
    lget(w, w.x)
    lget(w, w.y)
    i32c(w, line)
    call_idx(w, mul_slow_fn(w.g))
    op1(w, 11)
    return
  }
  lset(w, w.y)
  lset(w, w.x)
  lget(w, w.x)
  lget(w, w.y)
  if opc == "+" { op1(w, 124) } else { op1(w, 125) }
  ltee(w, w.r)
  // add: overflow iff ((x ^ r) & (y ^ r)) < 0 ; sub: iff ((x ^ y) & (x ^ r)) < 0
  lget(w, w.x)
  op1(w, 133)
  if opc == "+" {
    lget(w, w.r)
    lget(w, w.y)
    op1(w, 133)
  } else {
    lget(w, w.x)
    lget(w, w.y)
    op1(w, 133)
  }
  op1(w, 131)
  i64c(w, 0)
  op1(w, 83)
  if_trap(w, 1, line)
  lget(w, w.r)
}

// x (+|-) y where the result is known to move in one direction relative to one
// operand (`base_is_x`: the left one): `up` means result >= base unless it wrapped.
fn arith_sign(w: WFn, opc: Str, l: fn(), r: fn(), base_is_x: Bool, up: Bool, line: Int) {
  if w.g.native {
    l()
    r()
    native_checked(w, opc, line)
    return
  }
  xyz(w)
  l()
  r()
  lset(w, w.y)
  lset(w, w.x)
  lget(w, w.x)
  lget(w, w.y)
  if opc == "+" { op1(w, 124) } else { op1(w, 125) }
  ltee(w, w.r)
  if base_is_x { lget(w, w.x) } else { lget(w, w.y) }
  if up { op1(w, 83) } else { op1(w, 85) }
  if_trap(w, 1, line)
  lget(w, w.r)
}

// x (+|-) constant: a single comparison detects overflow.
fn arith_const(w: WFn, opc: Str, l: fn(), k: Int, line: Int) {
  if w.g.native {
    l()
    i64c(w, k)
    native_checked(w, opc, line)
    return
  }
  xyz(w)
  l()
  ltee(w, w.x)
  i64c(w, k)
  if opc == "+" { op1(w, 124) } else { op1(w, 125) }
  ltee(w, w.r)
  lget(w, w.x)
  let up = (opc == "+") == (k >= 0) // the result should not be below x
  if up { op1(w, 83) } else { op1(w, 85) }
  if_trap(w, 1, line)
  lget(w, w.r)
}

// Int operation. `real` says that e is the Binary node being compiled (with
// operands le and re); otherwise this is a compound assignment whose left value
// is produced by lt and whose right operand is re.
fn binary_int(w: WFn, o: Str, real: Bool, e: Expr, le: Expr, re: Expr, lt: fn(), line: Int) {
  let rt = fn() { wexpr(w, re) }
  var has_k = false
  var k = 0
  match re.kind {
    ExprKind.IntLit(v) {
      has_k = true
      k = v
    }
    _ { }
  }
  if o == "+" || o == "-" || o == "*" {
    if real && rng(w, e) {
      // proven not to overflow
      lt()
      rt()
      if o == "+" { op1(w, 124) } else if o == "-" { op1(w, 125) } else { op1(w, 126) }
      return
    }
    if o != "*" && !has_k && real {
      // If the sign of one operand is known, one comparison detects overflow.
      let ka = rng(w, le)
      let kb = rng(w, re)
      if kb && re.rlo >= 0 {
        arith_sign(w, o, lt, rt, true, o == "+", line)
        return
      }
      if kb && re.rhi <= 0 {
        arith_sign(w, o, lt, rt, true, o != "+", line)
        return
      }
      if o == "+" && ka && le.rlo >= 0 {
        arith_sign(w, o, lt, rt, false, true, line)
        return
      }
      if o == "+" && ka && le.rhi <= 0 {
        arith_sign(w, o, lt, rt, false, false, line)
        return
      }
    }
    if o == "*" {
      arith(w, "*", lt, rt, line)
    } else if has_k {
      if k == 0 { lt() } else { arith_const(w, o, lt, k, line) }
    } else {
      arith(w, o, lt, rt, line)
    }
    return
  }
  if o == "/" || o == "%" {
    var opc = 129
    if o == "/" { opc = 127 }
    var ka = false
    var kb = false
    var blo = 0
    var bhi = 0
    if real {
      ka = rng(w, le)
      kb = rng(w, re)
      blo = re.rlo
      bhi = re.rhi
    } else if has_k {
      kb = true
      blo = k
      bhi = k
    }
    let non_zero = kb && (blo > 0 || bhi < 0)
    let no_overflow = o == "%" || (kb && (blo > -1 || bhi < -1)) || (ka && le.rlo > MIN_I64)
    if non_zero && no_overflow {
      lt()
      rt()
      op1(w, opc)
      return
    }
    xyz(w)
    lt()
    rt()
    lset(w, w.y)
    lset(w, w.x)
    if !non_zero {
      lget(w, w.y)
      op1(w, 80)
      if_trap(w, 2, line)
    }
    if !no_overflow {
      lget(w, w.y)
      i64c(w, -1)
      op1(w, 81)
      lget(w, w.x)
      i64c(w, MIN_I64)
      op1(w, 81)
      op1(w, 113)
      if_trap(w, 1, line)
    }
    lget(w, w.x)
    lget(w, w.y)
    op1(w, opc)
    return
  }
  if o == "<<" || o == ">>" {
    var opc = 135
    if o == "<<" { opc = 134 }
    if has_k && k >= 0 && k < 64 {
      lt()
      i64c(w, k)
      op1(w, opc)
      return
    }
    xyz(w)
    lt()
    rt()
    ltee(w, w.y)
    i64c(w, 64)
    op1(w, 90)
    if_trap(w, 7, line)
    lget(w, w.y)
    op1(w, opc)
    return
  }
  var code = 0
  if o == "+%" { code = 124 }
  if o == "-%" { code = 125 }
  if o == "*%" { code = 126 }
  if o == "&" { code = 131 }
  if o == "|" { code = 132 }
  if o == "^" { code = 133 }
  if o == "==" { code = 81 }
  if o == "!=" { code = 82 }
  if o == "<" { code = 83 }
  if o == ">" { code = 85 }
  if o == "<=" { code = 87 }
  if o == ">=" { code = 89 }
  if code == 0 { panic("wgen: int op " + o) }
  lt()
  rt()
  op1(w, code)
}

// Emits `value (op) rhs` for a compound assignment; `lt` emits the current value.
fn wcompound(w: WFn, o: Str, ty: Type, lt: fn(), rhs: Expr, line: Int) {
  let k = tk(ty)
  if k == K_INT {
    binary_int(w, o, false, rhs, rhs, rhs, lt, line)
  } else if k == K_FLOAT {
    lt()
    wexpr(w, rhs)
    if o == "+" { op1(w, 160) } else if o == "-" { op1(w, 161) } else if o == "*" { op1(w, 162) } else { op1(w, 163) }
  } else {
    lt()
    wexpr(w, rhs)
    call_fn(w, "__str_concat")
  }
}

// ---- loop-invariant checked arithmetic ----------------------------------------
// `i * n + k` inside a loop that changes neither i, n nor k is computed once
// before the loop with wrapping arithmetic plus an "overflowed" flag. Inside the
// loop only the flag is tested, so the trap still happens exactly where (and
// only if) the original expression would have been evaluated.

fn mark_changed(stmts: [Stmt], changed: [Bool]) {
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
        mark_changed(then, changed)
        match els {
          some(b) { mark_changed(b, changed) }
          none { }
        }
      }
      StmtKind.While(_, body) { mark_changed(body, changed) }
      StmtKind.For(_, _, _, body) {
        changed[s.local] = true
        mark_changed(body, changed)
      }
      StmtKind.ForIn(_, _, body) {
        changed[s.local] = true
        mark_changed(body, changed)
      }
      StmtKind.Match(_, arms) {
        for a in arms {
          for l in a.locals {
            if l >= 0 { changed[l] = true }
          }
        }
        for a in arms { mark_changed(a.body, changed) }
      }
      _ { }
    }
  }
}

fn invariant(e: Expr, changed: [Bool]) -> Bool {
  if e.hv >= 0 { return true }
  match e.kind {
    ExprKind.IntLit(_) { return true }
    ExprKind.Ident(_) { return tk(e.ty) == K_INT && (e.sym == SYM_CONST || (e.sym == SYM_LOCAL && !changed[e.num])) }
    ExprKind.Binary(op, l, r) {
      if tk(e.oty) == K_INT && (op == "+" || op == "-" || op == "*") { return invariant(l, changed) && invariant(r, changed) }
      return false
    }
    _ { return false }
  }
}

fn hoist_expr(w: WFn, e: Expr, changed: [Bool]) {
  if e.hv >= 0 { return }
  match e.kind {
    ExprKind.Binary(_, l, r) {
      if invariant(e, changed) {
        if !rng(w, e) {
          let v = wtmp(w, [W_I64])
          let f = wtmp(w, [W_I32])
          i32c(w, 0)
          lset(w, f)
          no_trap(w, e, f)
          lset(w, v)
          e.hv = v
          e.hf = f
        }
        return
      }
      hoist_expr(w, l, changed)
      hoist_expr(w, r, changed)
    }
    ExprKind.Unary(_, inner) { hoist_expr(w, inner, changed) }
    ExprKind.SomeOf(inner) { hoist_expr(w, inner, changed) }
    ExprKind.Try(inner) { hoist_expr(w, inner, changed) }
    ExprKind.Call(callee, call_args) {
      if e.ck == CK_CLOSURE { hoist_expr(w, callee, changed) }
      for a in call_args { hoist_expr(w, a.value, changed) }
    }
    ExprKind.Index(base, idx) {
      hoist_expr(w, base, changed)
      hoist_expr(w, idx, changed)
    }
    ExprKind.Field(base, _) {
      if e.ck == CK_FIELD { hoist_expr(w, base, changed) }
    }
    ExprKind.ArrayLit(elems) {
      for x in elems { hoist_expr(w, x, changed) }
    }
    ExprKind.Repeat(value, count) {
      hoist_expr(w, value, changed)
      hoist_expr(w, count, changed)
    }
    _ { }
  }
}

fn hoist_stmts(w: WFn, stmts: [Stmt], changed: [Bool]) {
  for s in stmts {
    match s.kind {
      StmtKind.Let(_, _, _, init) { hoist_expr(w, init, changed) }
      StmtKind.Assign(_, target, value) {
        hoist_expr(w, target, changed)
        hoist_expr(w, value, changed)
      }
      StmtKind.If(cond, then, els) {
        hoist_expr(w, cond, changed)
        hoist_stmts(w, then, changed)
        match els {
          some(b) { hoist_stmts(w, b, changed) }
          none { }
        }
      }
      StmtKind.While(cond, body) {
        hoist_expr(w, cond, changed)
        hoist_stmts(w, body, changed)
      }
      StmtKind.For(_, from, to, body) {
        hoist_expr(w, from, changed)
        hoist_expr(w, to, changed)
        hoist_stmts(w, body, changed)
      }
      StmtKind.ForIn(_, iter, body) {
        hoist_expr(w, iter, changed)
        hoist_stmts(w, body, changed)
      }
      StmtKind.Return(value) {
        match value {
          some(v) { hoist_expr(w, v, changed) }
          none { }
        }
      }
      StmtKind.ExprStmt(e) { hoist_expr(w, e, changed) }
      StmtKind.Match(subject, arms) {
        hoist_expr(w, subject, changed)
        for a in arms { hoist_stmts(w, a.body, changed) }
      }
      _ { }
    }
  }
}

// Hoists the invariant checked expressions of a loop (body, optional condition).
fn hoist_invariants(w: WFn, stmts: [Stmt], cond: Expr?, loop_local: Int) {
  let changed = [false; len(w.f.locals)]
  if loop_local >= 0 { changed[loop_local] = true }
  mark_changed(stmts, changed)
  match cond {
    some(cx) { hoist_expr(w, cx, changed) }
    none { }
  }
  hoist_stmts(w, stmts, changed)
}

// Emits the value of invariant expression e without trapping; overflow is OR-ed into flag f.
fn no_trap(w: WFn, e: Expr, f: Int) {
  if e.hv >= 0 {
    lget(w, f)
    lget(w, e.hf)
    op1(w, 114)
    lset(w, f)
    lget(w, e.hv)
    return
  }
  match e.kind {
    ExprKind.Binary(op, l, r) {
      no_trap(w, l, f)
      no_trap(w, r, f)
      if rng(w, e) {
        if op == "+" { op1(w, 124) } else if op == "-" { op1(w, 125) } else { op1(w, 126) }
        return
      }
      xyz(w)
      lset(w, w.y)
      lset(w, w.x)
      if op == "*" {
        lget(w, f)
        lget(w, w.x)
        lget(w, w.y)
        call_idx(w, mul_ovf_fn(w.g))
        op1(w, 114)
        lset(w, f)
        lget(w, w.x)
        lget(w, w.y)
        op1(w, 126)
        return
      }
      lget(w, w.x)
      lget(w, w.y)
      if op == "+" { op1(w, 124) } else { op1(w, 125) }
      lset(w, w.r)
      lget(w, f)
      lget(w, w.x)
      lget(w, w.r)
      op1(w, 133)
      if op == "+" {
        lget(w, w.y)
        lget(w, w.r)
        op1(w, 133)
      } else {
        lget(w, w.x)
        lget(w, w.y)
        op1(w, 133)
      }
      op1(w, 131)
      i64c(w, 0)
      op1(w, 83)
      op1(w, 114)
      lset(w, f)
      lget(w, w.r)
    }
    _ { wexpr(w, e) }
  }
}

// ---- expressions ------------------------------------------------------------

// Checks that the i64 in local ti is a valid index for a list (list_local >= 0)
// or a string (str_local >= 0).
// `while i < end { body; i += 1 }` (i and end are locals)
fn wfor_loop(w: WFn, i: Int, end: Int, body: [Stmt]) {
  op2(w, 2, 64)
  w.depth += 1
  op2(w, 3, 64)
  w.depth += 1
  lget(w, i)
  lget(w, end)
  op3(w, 89, 13, 1) // i >= end -> exit
  op2(w, 2, 64)
  w.depth += 1
  push(w.loop_brk, w.depth - 2)
  push(w.loop_cont, w.depth)
  wblock(w, body)
  let _ = pop(w.loop_brk)
  let _ = pop(w.loop_cont)
  op1(w, 11)
  w.depth -= 1
  lget(w, i)
  i64c(w, 1)
  op1(w, 124)
  lset(w, i) // cannot overflow: i < end
  op2(w, 12, 0)
  op1(w, 11)
  w.depth -= 1
  op1(w, 11)
  w.depth -= 1
}

// Loop versioning (see cgen.ink, which shares the analysis): an innermost `for j in a..b` loop
// that accesses xs[j] or xs[k + j] (xs and k unchanged in it, nothing called or allocated) is
// generated twice. One test before it proves every such index in bounds and its sum free of
// overflow for the whole range; then the version without those checks runs, else the checked
// one, so a trap still happens exactly where it would. k must be a local, a literal, or an
// expression the loop invariant hoisting already computed (its overflow is part of the test):
// evaluating anything else early could trap too early.
fn wfor_versioned(w: WFn, s: Stmt, i: Int, end: Int, body: [Stmt]) -> Bool {
  if w.fast || !lv_stmts_ok(body) { return false }
  let changed = [false; len(w.f.locals)]
  changed[s.local] = true
  lv_changed(body, changed)
  let cands: [LvCand] = []
  lv_find(body, changed, s.local, cands)
  if len(cands) == 0 || len(cands) > 12 { return false }
  for c in cands {
    if c.has_base && c.base.hv < 0 && local_of(w, c.base) < 0 {
      match c.base.kind {
        ExprKind.IntLit(_) { }
        _ { return false }
      }
    }
  }
  let g = w.g
  let ok = wtmp(w, [W_I32])
  let last = wtmp(w, [W_I64])
  let lo = wtmp(w, [W_I64])
  let hi = wtmp(w, [W_I64])
  // ok = i < end; last = end - 1 (no overflow when the loop runs at all)
  lget(w, i)
  lget(w, end)
  op1(w, 83)
  lset(w, ok)
  lget(w, end)
  i64c(w, 1)
  op1(w, 125)
  lset(w, last)
  let first = len(w.fast_data)
  for c in cands {
    let elem = inner_of(c.arr.ty)
    let lt = list_idx(g, elem)
    let arr = w.lmap[c.arr.num]
    var bl = -1
    if c.has_base {
      bl = wtmp(w, [W_I64])
      if c.base.hv >= 0 {
        // ok &= no overflow in k
        lget(w, ok)
        lget(w, c.base.hf)
        op2(w, 69, 113)
        lset(w, ok)
        lget(w, c.base.hv)
      } else {
        let l = local_of(w, c.base)
        if l >= 0 { lget(w, l) } else { wexpr(w, c.base) }
      }
      lset(w, bl)
      fast_sum(w, ok, bl, i, lo)
      fast_sum(w, ok, bl, last, hi)
    } else {
      lget(w, i)
      lset(w, lo)
      lget(w, last)
      lset(w, hi)
    }
    // ok &= lo >= 0 && hi < len(xs)
    lget(w, ok)
    lget(w, lo)
    i64c(w, 0)
    op1(w, 89)
    op1(w, 113)
    lget(w, hi)
    lget(w, arr)
    gc2(w, 2, lt, 1)
    op2(w, 173, 83)
    op1(w, 113)
    lset(w, ok)
    let data = wtmp(w, ref_type(array_idx(g, elem)))
    lget(w, arr)
    gc2(w, 2, lt, 0)
    lset(w, data)
    c.node.fx = len(w.fast_data)
    push(w.fast_data, data)
    push(w.fast_base, bl)
    push(w.fast_var, i)
  }
  lget(w, ok)
  op2(w, 4, 64)
  w.depth += 1
  w.fast = true
  wfor_loop(w, i, end, body)
  w.fast = false
  op1(w, 5)
  wfor_loop(w, i, end, body)
  op1(w, 11)
  w.depth -= 1
  for c in cands { c.node.fx = -1 }
  let _ = first
  return true
}

// out = k + v; ok &= the sum did not overflow ((k ^ out) & (v ^ out) >= 0)
fn fast_sum(w: WFn, ok: Int, k: Int, v: Int, out: Int) {
  lget(w, k)
  lget(w, v)
  op1(w, 124)
  lset(w, out)
  lget(w, ok)
  lget(w, k)
  lget(w, out)
  op1(w, 133)
  lget(w, v)
  lget(w, out)
  op1(w, 133)
  op1(w, 131)
  i64c(w, 0)
  op1(w, 89)
  op1(w, 113)
  lset(w, ok)
}

// The i32 index of candidate access fx in the unchecked version: k + j (or j), known in range.
fn fast_index(w: WFn, fx: Int) {
  lget(w, w.fast_var[fx])
  if w.fast_base[fx] >= 0 {
    lget(w, w.fast_base[fx])
    op1(w, 124)
  }
  op1(w, 167)
}

// The wasm local holding e, if e is just a local variable (else -1).
fn local_of(w: WFn, e: Expr) -> Int {
  if e.hv >= 0 { return -1 }
  match e.kind {
    ExprKind.Ident(_) {
      if e.sym == SYM_LOCAL { return w.lmap[e.num] }
    }
    _ { }
  }
  return -1
}

// Whether evaluating e calls nothing (so it cannot change a local).
fn no_effects(e: Expr) -> Bool {
  match e.kind {
    ExprKind.IntLit(_) { return true }
    ExprKind.BoolLit(_) { return true }
    ExprKind.Ident(_) { return true }
    ExprKind.Unary(_, x) { return no_effects(x) }
    ExprKind.Binary(_, l, r) { return no_effects(l) && no_effects(r) }
    ExprKind.Index(b, i) { return no_effects(b) && no_effects(i) }
    _ { return false }
  }
}

fn bounds_check(w: WFn, ti: Int, list_local: Int, list_type: Int, str_local: Int, line: Int) {
  lget(w, ti)
  if str_local >= 0 {
    lget(w, str_local)
    gc0(w, 15)
  } else {
    lget(w, list_local)
    gc2(w, 2, list_type, 1)
  }
  op2(w, 173, 90) // i64.extend_i32_u ; i64.ge_u
  if_trap(w, 3, line)
}

fn wexpr(w: WFn, e: Expr) {
  let g = w.g
  let line = wloc(w, e.pos)
  if e.hv >= 0 {
    lget(w, e.hf)
    if_trap(w, 1, line)
    lget(w, e.hv)
    return
  }
  match e.kind {
    ExprKind.IntLit(v) { i64c(w, v) }
    ExprKind.FloatLit(text) {
      op1(w, 68)
      append(w.c, f64_bytes(float_bits(text)))
    }
    ExprKind.BoolLit(b) {
      if b { i32c(w, 1) } else { i32c(w, 0) }
    }
    ExprKind.StrLit(s) {
      op1(w, 35)
      wu(w, str_global(g, s))
    }
    ExprKind.NoneLit {
      op1(w, 208)
      append(w.c, heap_idx(g, e.ty))
    }
    ExprKind.SomeOf(inner) {
      wexpr(w, inner)
      let it = inner_of(e.ty)
      if !w_is_ref(g, it) { gc1(w, 0, box_idx(g, it)) }
    }
    ExprKind.Ident(_) {
      if e.sym == SYM_LOCAL {
        lget(w, w.lmap[e.num])
      } else if e.sym == SYM_FN {
        op1(w, 35)
        wu(w, fn_ref_global(g, e.ref))
      } else {
        wexpr(w, unwrap(unwrap(map_get(g.ck.consts, e.ref)).value))
      }
    }
    ExprKind.Lambda(_) {
      let lam = unwrap(e.lam)
      let base = clos_base(g, fn_of(e.ty))
      let n = g.lambda_count
      g.lambda_count += 1
      // closure type for this function: code pointer + captured values
      let env_type = reserve_type(g, "env:" + Str(n))
      let bytes = [79, 1]
      append(bytes, uleb(base))
      push(bytes, 95)
      append(bytes, uleb(len(lam.captures) + 1))
      append(bytes, ref_type(base + 1))
      push(bytes, 0)
      for cap in lam.captures {
        append(bytes, vt(g, lam.locals[cap.inner]))
        push(bytes, 0)
      }
      g.gc_types[env_type] = bytes
      let fidx = -1 - helper_slot(g, "lambda:" + Str(n))
      set_func(g, fidx, wgen_fn(g, lam, env_type, base + 1))
      add_func_ref(g, fidx)
      op1(w, 210)
      wu(w, fidx)
      for cap in lam.captures { lget(w, w.lmap[cap.outer]) }
      gc1(w, 0, env_type)
    }
    ExprKind.Field(base, _) {
      if e.ck == CK_VARIANT {
        if unwrap(map_get(g.ck.enums, e.ref)).plain {
          i32c(w, e.num)
        } else {
          op1(w, 35)
          wu(w, variant_global(g, e.ref, e.num))
        }
      } else {
        wexpr(w, base)
        gc2(w, 2, struct_idx(g, e.ref), e.num)
      }
    }
    ExprKind.Index(base, idx) {
      let ti = wtmp(w, [W_I64])
      if tk(base.ty) == K_STR {
        let ts = wtmp(w, ref_type(0))
        wexpr(w, base)
        lset(w, ts)
        wexpr(w, idx)
        lset(w, ti)
        bounds_check(w, ti, -1, 0, ts, line)
        lget(w, ts)
        lget(w, ti)
        op1(w, 167)
        gc1(w, 13, 0)
        op1(w, 173)
      } else if w.fast && e.fx >= 0 {
        // in the unchecked version of a loop: every index was checked before it
        let elem = inner_of(base.ty)
        lget(w, w.fast_data[e.fx])
        fast_index(w, e.fx)
        // the native back end: an access of its own without the array's checks (0xFB 120)
        gc1(w, g.native ? 120 : get_op(elem), array_idx(g, elem))
      } else {
        let elem = inner_of(base.ty)
        let lt = list_idx(g, elem)
        let at = array_idx(g, elem)
        // a list in a local, indexed by an expression that changes no local: the local itself
        // (no copy, one local fewer in the loop)
        var ta = local_of(w, base)
        if ta < 0 || !no_effects(idx) {
          ta = wtmp(w, ref_type(lt))
          wexpr(w, base)
          lset(w, ta)
        }
        wexpr(w, idx)
        lset(w, ti)
        bounds_check(w, ti, ta, lt, -1, line)
        lget(w, ta)
        gc2(w, 2, lt, 0)
        lget(w, ti)
        op1(w, 167)
        gc1(w, get_op(elem), at)
      }
    }
    ExprKind.ArrayLit(elems) {
      let elem = inner_of(e.ty)
      if len(elems) > 10000 {
        // engines limit array.new_fixed: fill a default array instead
        let at = array_idx(g, elem)
        let t = wtmp(w, ref_type(at))
        i32c(w, len(elems))
        gc1(w, 7, at)
        lset(w, t)
        for i in 0..len(elems) {
          lget(w, t)
          i32c(w, i)
          wexpr(w, elems[i])
          gc1(w, 14, at)
        }
        lget(w, t)
        i32c(w, len(elems))
        gc1(w, 0, list_idx(g, elem))
        return
      }
      for el in elems { wexpr(w, el) }
      gc2(w, 8, array_idx(g, elem), len(elems))
      i32c(w, len(elems))
      gc1(w, 0, list_idx(g, elem))
    }
    ExprKind.Repeat(value, count) {
      let elem = inner_of(e.ty)
      let tn = wtmp(w, [W_I64])
      wexpr(w, value)
      wexpr(w, count)
      ltee(w, tn)
      i64c(w, 2147483632)
      op1(w, 86)
      if_trap(w, 8, line) // n (unsigned) > max (also catches negatives)
      lget(w, tn)
      op1(w, 167)
      gc1(w, 6, array_idx(g, elem))
      lget(w, tn)
      op1(w, 167)
      gc1(w, 0, list_idx(g, elem))
    }
    ExprKind.Unary(op, inner) {
      if op == "!" {
        wexpr(w, inner)
        op1(w, 69)
      } else if tk(e.ty) == K_FLOAT {
        wexpr(w, inner)
        op1(w, 154)
      } else if rng(w, e) {
        i64c(w, 0)
        wexpr(w, inner)
        op1(w, 125)
      } else {
        xyz(w)
        wexpr(w, inner)
        ltee(w, w.x)
        i64c(w, MIN_I64)
        op1(w, 81)
        if_trap(w, 1, line)
        i64c(w, 0)
        lget(w, w.x)
        op1(w, 125)
      }
    }
    ExprKind.Binary(op, l, r) { wbinary(w, e, op, l, r, line) }
    ExprKind.Call(callee, call_args) { wcall(w, e, callee, call_args, line) }
    ExprKind.Try(inner) {
      let it = inner_of(inner.ty)
      let ret_inner = inner_of(w.f.ret)
      let rs = res_idx(g, it)
      let rd = res_idx(g, ret_inner)
      let t = wtmp(w, vt(g, inner.ty))
      wexpr(w, inner)
      ltee(w, t)
      gc2(w, 2, rs, 0)
      op2(w, 209, 69)
      op2(w, 4, 64)
      if rs == rd {
        lget(w, t)
      } else {
        lget(w, t)
        gc2(w, 2, rs, 0)
        default_value(w, vt(g, ret_inner))
        gc1(w, 0, rd)
      }
      op1(w, 15)
      op1(w, 11)
      lget(w, t)
      gc2(w, 2, rs, 1)
    }
  }
}

fn wbinary(w: WFn, e: Expr, o: Str, l: Expr, r: Expr, line: Int) {
  let g = w.g
  if o == "&&" {
    wexpr(w, l)
    op2(w, 4, W_I32)
    wexpr(w, r)
    op1(w, 5)
    i32c(w, 0)
    op1(w, 11)
    return
  }
  if o == "||" {
    wexpr(w, l)
    op2(w, 4, W_I32)
    i32c(w, 1)
    op1(w, 5)
    wexpr(w, r)
    op1(w, 11)
    return
  }
  if o == "?:" {
    match r.kind {
      ExprKind.Binary(_, x, y) {
        wexpr(w, l)
        op1(w, 4)
        append(w.c, vt(g, e.ty))
        wexpr(w, x)
        op1(w, 5)
        wexpr(w, y)
        op1(w, 11)
      }
      _ { }
    }
    return
  }
  if o == "??" {
    let it = inner_of(l.ty)
    let t = wtmp(w, vt(g, l.ty))
    wexpr(w, l)
    ltee(w, t)
    op1(w, 209)
    op1(w, 4)
    append(w.c, vt(g, e.ty))
    wexpr(w, r)
    op1(w, 5)
    lget(w, t)
    if !w_is_ref(g, it) { gc2(w, 2, box_idx(g, it), 0) }
    op1(w, 11)
    return
  }
  let k = tk(e.oty)
  if k == K_OPT {
    // T? == T?, T? == T, T? == none
    let it = inner_of(e.oty)
    let ta = wtmp(w, vt(g, l.ty))
    let tb = wtmp(w, vt(g, r.ty))
    let both = tk(r.ty) == K_OPT
    wexpr(w, l)
    lset(w, ta)
    wexpr(w, r)
    lset(w, tb)
    lget(w, ta)
    op1(w, 209)
    if both {
      lget(w, tb)
      op1(w, 209)
      op1(w, 114)
    }
    op2(w, 4, W_I32)
    if both {
      lget(w, ta)
      op1(w, 209)
      lget(w, tb)
      op1(w, 209)
      op1(w, 113)
    } else {
      i32c(w, 0)
    }
    op1(w, 5)
    lget(w, ta)
    if !w_is_ref(g, it) { gc2(w, 2, box_idx(g, it), 0) }
    lget(w, tb)
    if both && !w_is_ref(g, it) { gc2(w, 2, box_idx(g, it), 0) }
    if tk(it) == K_INT {
      op1(w, 81)
    } else if tk(it) == K_FLOAT {
      op1(w, 97)
    } else if tk(it) == K_STR {
      call_fn(w, "__str_eq")
    } else {
      op1(w, 70)
    }
    op1(w, 11)
    if o == "!=" { op1(w, 69) }
    return
  }
  if k == K_INT {
    binary_int(w, o, true, e, l, r, fn() { wexpr(w, l) }, line)
    return
  }
  wexpr(w, l)
  wexpr(w, r)
  if k == K_FLOAT {
    var code = 0
    if o == "+" { code = 160 }
    if o == "-" { code = 161 }
    if o == "*" { code = 162 }
    if o == "/" { code = 163 }
    if o == "==" { code = 97 }
    if o == "!=" { code = 98 }
    if o == "<" { code = 99 }
    if o == ">" { code = 100 }
    if o == "<=" { code = 101 }
    if o == ">=" { code = 102 }
    op1(w, code)
    return
  }
  if k == K_STR {
    if o == "+" {
      call_fn(w, "__str_concat")
    } else if o == "==" || o == "!=" {
      call_fn(w, "__str_eq")
      if o == "!=" { op1(w, 69) }
    } else {
      call_fn(w, "__str_cmp")
      i64c(w, 0)
      var cmp = 83 // i64.lt_s
      if o == ">" { cmp = 85 }
      if o == "<=" { cmp = 87 }
      if o == ">=" { cmp = 89 }
      op1(w, cmp)
    }
    return
  }
  // Bool and payload-free enums
  if o == "==" { op1(w, 70) } else { op1(w, 71) }
}

// Int argument -> i32
fn wwrap(w: WFn, a: Arg) {
  wexpr(w, a.value)
  op1(w, 167)
}

fn wcall(w: WFn, e: Expr, callee: Expr, a: [Arg], line: Int) {
  let g = w.g
  if e.ck == CK_FN {
    for x in a { wexpr(w, x.value) }
    if !w.f.prelude && line != 0 {
      match map_get(g.ck.fns, e.ref) {
        some(callee_fn) {
          if callee_fn.prelude {
            // a standard function has no lines of its own: a trap inside it (line 0) keeps this one
            i32c(w, line)
            op2(w, 36, 1)
          }
        }
        none { }
      }
    }
    if g.native && !w.f.prelude && line != 0 {
      match map_get(g.ck.fns, e.ref) {
        some(callee_fn) {
          if !callee_fn.prelude {
            // for the call path of a trap: where this call is and which line it is on
            push(g.calls, w.f.name)
            push(g.call_at, len(w.c))
            push(g.call_at, line)
          }
        }
        none { }
      }
    }
    call_fn(w, e.ref)
    if tk(e.ty) == K_NEVER { op1(w, 0) }
    return
  }
  if e.ck == CK_CLOSURE {
    let base = clos_base(g, fn_of(callee.ty))
    let t = wtmp(w, ref_type(base))
    wexpr(w, callee)
    ltee(w, t)
    for x in a { wexpr(w, x.value) }
    lget(w, t)
    gc2(w, 2, base, 0)
    op1(w, 20) // call_ref
    wu(w, base + 1)
    return
  }
  if e.ck == CK_STRUCT {
    for x in a { wexpr(w, x.value) }
    gc1(w, 0, struct_idx(g, e.ref))
    return
  }
  if e.ck == CK_VARIANT {
    i32c(w, e.num)
    for x in a { wexpr(w, x.value) }
    gc1(w, 0, variant_idx(g, e.ref, e.num))
    return
  }
  let name = e.ref
  if e.ck == CK_CONV {
    if name == "i2f" {
      wexpr(w, a[0].value)
      op1(w, 185)
    } else if name == "f2i" {
      let t = wtmp(w, [W_F64])
      wexpr(w, a[0].value)
      ltee(w, t)
      op1(w, 68)
      append(w.c, f64_bytes(-4332462841530417152)) // -2^63
      op1(w, 102)
      lget(w, t)
      op1(w, 68)
      append(w.c, f64_bytes(4890909195324358656))  // 2^63
      op1(w, 99)
      op2(w, 113, 69)
      if_trap(w, 9, line)
      lget(w, t)
      op1(w, 176)
    } else {
      wexpr(w, a[0].value)
      if name == "i2s" { call_fn(w, "__int_to_str") } else if name == "f2s" { call_fn(w, "__float_to_str") } else { call_fn(w, "__bool_to_str") }
    }
    return
  }
  if e.ck == CK_BUILTIN {
    if name == "len" {
      let t = a[0].value.ty
      wexpr(w, a[0].value)
      if tk(t) == K_STR { gc0(w, 15) } else { gc2(w, 2, list_idx(g, inner_of(t)), 1) }
      op1(w, 173)
    } else if name == "push" {
      wexpr(w, a[0].value)
      wexpr(w, a[1].value)
      call_idx(w, push_fn(g, inner_of(a[0].value.ty)))
    } else if name == "pop" {
      wexpr(w, a[0].value)
      i32c(w, line)
      call_idx(w, pop_fn(g, inner_of(a[0].value.ty)))
    } else if name == "ok" {
      op1(w, 208)
      append(w.c, sleb(0))
      wexpr(w, a[0].value)
      gc1(w, 0, res_idx(g, inner_of(e.ty)))
    } else if name == "err" {
      wexpr(w, a[0].value)
      default_value(w, vt(g, inner_of(e.ty)))
      gc1(w, 0, res_idx(g, inner_of(e.ty)))
    } else if name == "unwrap" {
      let ot = a[0].value.ty
      let t = wtmp(w, vt(g, ot))
      let it = inner_of(ot)
      if tk(ot) == K_RES {
        let rs = res_idx(g, it)
        wexpr(w, a[0].value)
        ltee(w, t)
        gc2(w, 2, rs, 0)
        op2(w, 209, 69)
        op2(w, 4, 64)
        lget(w, t)
        gc2(w, 2, rs, 0)
        call_fn(w, "__panic_store")
        wtrap(w, 6, line)
        op1(w, 11)
        lget(w, t)
        gc2(w, 2, rs, 1)
      } else {
        wexpr(w, a[0].value)
        ltee(w, t)
        op1(w, 209)
        if_trap(w, 5, line)
        lget(w, t)
        if !w_is_ref(g, it) { gc2(w, 2, box_idx(g, it), 0) }
      }
    } else if name == "panic" {
      wexpr(w, a[0].value)
      call_fn(w, "__panic_store")
      wtrap(w, 6, line)
    } else if name == "exit" {
      wwrap(w, a[0])
      call_idx(w, unwrap(map_get(g.import_idx, "proc_exit")))
      op1(w, 0)
    } else if name == "assert" {
      wexpr(w, a[0].value)
      op3(w, 69, 4, 64)
      wexpr(w, a[1].value)
      call_fn(w, "__panic_store")
      wtrap(w, 6, line)
      op1(w, 11)
    } else if name == "sqrt" {
      wexpr(w, a[0].value)
      op1(w, 159)
    } else if name == "floor" {
      wexpr(w, a[0].value)
      op1(w, 156)
    } else {
      wexpr(w, a[0].value)
      op1(w, 155)
    }
    return
  }
  // intrinsics (prelude only)
  if g.native {
    // the native back end implements the host intrinsics in Ink (lib/native.ink, `__nat_...`)
    // on top of a few imports of its own runtime
    let nat = "__nat_" + substr(name, 2, len(name))
    if map_has(g.fn_index, nat) {
      for x in a { wexpr(w, x.value) }
      call_fn(w, nat)
      return
    }
    if name == "__lock" || name == "__unlock" || name == "__wake" || name == "__wait" || name == "__spawn" || name == "__release_pages" || name == "__blob_free"
      || name == "__thread_start" || name == "__chan_send" || name == "__chan_recv" || name == "__chan_recv_any" {
        for x in a { wexpr(w, x.value) }
        call_idx(w, unwrap(map_get(g.import_idx, "ink" + substr(name, 1, len(name)))))
        return
      }
    if name == "__poke8" || name == "__poke32" || name == "__poke64" {
      for x in a { wexpr(w, x.value) }
      call_idx(w, unwrap(map_get(g.import_idx, "ink" + substr(name, 1, len(name)))))
      return
    }
    if name == "__sys" || name == "__win" || name == "__mem_addr" || name == "__native_flags" || name == "__heap_bytes" || name == "__argv_block" || name == "__str_addr" || name == "__peek8" || name == "__peek32" || name == "__peek64" || name == "__state_addr" || name == "__call_ptr" || name == "__dl_sym" {
      for x in a { wexpr(w, x.value) }
      call_idx(w, unwrap(map_get(g.import_idx, "ink" + substr(name, 1, len(name)))))
      return
    }
  }
  if name == "__mem64" {
    wwrap(w, a[0])
    wexpr(w, a[1].value)
    op3(w, 55, 3, 0)
    return
  }
  if name == "__str_new" {
    let t = wtmp(w, [W_I64])
    wexpr(w, a[0].value)
    ltee(w, t)
    i64c(w, 2147483632)
    op1(w, 86)
    if_trap(w, 8, line)
    lget(w, t)
    op1(w, 167)
    gc1(w, 7, 0)
  } else if name == "__str_set" {
    wexpr(w, a[0].value)
    wwrap(w, a[1])
    wwrap(w, a[2])
    gc1(w, 14, 0)
  } else if name == "__str_copy" {
    wexpr(w, a[0].value)
    wwrap(w, a[1])
    wexpr(w, a[2].value)
    wwrap(w, a[3])
    wwrap(w, a[4])
    gc2(w, 17, 0, 0)
  } else if name == "__mem8" {
    wwrap(w, a[0])
    wwrap(w, a[1])
    op3(w, 58, 0, 0)
  } else if name == "__mem32" {
    wwrap(w, a[0])
    wwrap(w, a[1])
    op3(w, 54, 2, 0)
  } else if name == "__load8" {
    wwrap(w, a[0])
    op3(w, 45, 0, 0)
    op1(w, 173)
  } else if name == "__load32" {
    wwrap(w, a[0])
    op3(w, 40, 2, 0)
    op1(w, 173)
  } else if name == "__load64" {
    wwrap(w, a[0])
    op3(w, 41, 3, 0)
  } else if name == "__f64_bits" {
    wexpr(w, a[0].value)
    op1(w, 189)
  } else if name == "__f64_from_bits" {
    wexpr(w, a[0].value)
    op1(w, 191)
  } else if name == "__fd_write" || name == "__ffd_write" || name == "__fd_read" || name == "__ffd_read" {
    for x in a { wwrap(w, x) }
    if ends_with(name, "write") {
      call_idx(w, unwrap(map_get(g.import_idx, "fd_write")))
    } else {
      call_idx(w, unwrap(map_get(g.import_idx, "fd_read")))
    }
    op1(w, 173)
  } else if name == "__path_open" {
    // (path_ptr, path_len, oflags, rights) -> errno; the new fd is stored at memory[12]
    i32c(w, 3)
    i32c(w, 0)
    wwrap(w, a[0])
    wwrap(w, a[1])
    wwrap(w, a[2])
    wexpr(w, a[3].value)
    wexpr(w, a[3].value)
    i32c(w, 0)
    i32c(w, 12)
    call_idx(w, unwrap(map_get(g.import_idx, "path_open")))
    op1(w, 173)
  } else if name == "__fd_close" {
    wwrap(w, a[0])
    call_idx(w, unwrap(map_get(g.import_idx, "fd_close")))
    op1(w, 173)
  } else if name == "__env_get" {
    // no environment variables on these hosts
    i64c(w, -1)
  } else if starts_with(name, "__proc_") || starts_with(name, "__pfd_") || starts_with(name, "__dev_") || starts_with(name, "__ffi_") {
    // no other programs either: proc_run reports "not available"
    i64c(w, -8)
  } else if name == "__args_sizes" || name == "__args_get" || name == "__random" {
    wwrap(w, a[0])
    wwrap(w, a[1])
    var key = "random"
    if name == "__args_sizes" { key = "args_sizes" }
    if name == "__args_get" { key = "args_get" }
    call_idx(w, unwrap(map_get(g.import_idx, key)))
    op1(w, 173)
  } else if name == "__sleep" || name == "__append_ok" || name == "__dir_entry" || name == "__mem_stat" || name == "__file_remove" || name == "__file_op" {
    i64c(w, -8)
  } else if name == "__clock" || name == "__wall" {
    // WASI clock ids: 0 = wall clock, 1 = monotonic
    if name == "__wall" { i32c(w, 0) } else { i32c(w, 1) }
    i64c(w, 1)
    wwrap(w, a[0])
    call_idx(w, unwrap(map_get(g.import_idx, "clock")))
    op1(w, 173)
  } else {
    panic("wgen: unknown call " + name)
  }
}

// ---- statements -------------------------------------------------------------

fn wblock(w: WFn, stmts: [Stmt]) {
  for s in stmts { wstmt(w, s) }
}

fn wstmt(w: WFn, s: Stmt) {
  let g = w.g
  let line = wloc(w, s.pos)
  match s.kind {
    StmtKind.Let(is_mut, name, _, init) {
      wexpr(w, init)
      if tk(init.ty) == K_NEVER { return }
      if !is_mut && tk(init.ty) == K_INT && rng(w, init) {
        w.lr_has[s.local] = true
        w.lr_lo[s.local] = init.rlo
        w.lr_hi[s.local] = init.rhi
      }
      if name == "_" { op1(w, 26) } else { lset(w, w.lmap[s.local]) }
    }
    StmtKind.Assign(op, target, value) { wassign(w, s, op, target, value, line) }
    StmtKind.If(cond, then, els) {
      wexpr(w, cond)
      op2(w, 4, 64)
      w.depth += 1
      wblock(w, then)
      match els {
        some(b) {
          op1(w, 5)
          wblock(w, b)
        }
        none { }
      }
      op1(w, 11)
      w.depth -= 1
    }
    StmtKind.While(cond, body) {
      hoist_invariants(w, body, some(cond), -1)
      op2(w, 2, 64)
      w.depth += 1
      op2(w, 3, 64)
      w.depth += 1
      push(w.loop_brk, w.depth - 1)
      push(w.loop_cont, w.depth)
      var always = false
      match cond.kind {
        ExprKind.BoolLit(b) { always = b }
        _ { }
      }
      if !always {
        wexpr(w, cond)
        op3(w, 69, 13, 1)
      }
      wblock(w, body)
      op2(w, 12, 0)
      let _ = pop(w.loop_brk)
      let _ = pop(w.loop_cont)
      op1(w, 11)
      w.depth -= 1
      op1(w, 11)
      w.depth -= 1
    }
    StmtKind.For(_, from, to, body) {
      let i = w.lmap[s.local]
      let end = wtmp(w, [W_I64])
      wexpr(w, from)
      lset(w, i)
      wexpr(w, to)
      lset(w, end)
      // inside the body: from <= i < to, so i never exceeds MAX - 1
      var lo = MIN_I64
      if rng(w, from) { lo = from.rlo }
      var hi = MAX_I64 - 1
      if rng(w, to) {
        // to.rhi - 1 cannot overflow unless to.rhi is MIN, in which case the loop never runs
        if to.rhi == MIN_I64 { hi = MIN_I64 } else { hi = to.rhi - 1 }
      }
      if lo <= hi && !(rng(w, to) && to.rhi == MIN_I64) {
        w.lr_has[s.local] = true
        w.lr_lo[s.local] = lo
        w.lr_hi[s.local] = hi
      }
      hoist_invariants(w, body, none, s.local)
      if !wfor_versioned(w, s, i, end, body) { wfor_loop(w, i, end, body) }
    }
    StmtKind.ForIn(_, iter, body) {
      let elem = inner_of(iter.ty)
      let lt = list_idx(g, elem)
      let at = array_idx(g, elem)
      let x = w.lmap[s.local]
      let ta = wtmp(w, ref_type(lt))
      let ti = wtmp(w, [W_I32])
      wexpr(w, iter)
      lset(w, ta)
      hoist_invariants(w, body, none, s.local)
      op2(w, 2, 64)
      w.depth += 1
      op2(w, 3, 64)
      w.depth += 1
      lget(w, ti)
      lget(w, ta)
      gc2(w, 2, lt, 1)
      op3(w, 79, 13, 1) // idx >= len -> exit (len re-read each iteration)
      lget(w, ta)
      gc2(w, 2, lt, 0)
      lget(w, ti)
      gc1(w, get_op(elem), at)
      lset(w, x)
      op2(w, 2, 64)
      w.depth += 1
      push(w.loop_brk, w.depth - 2)
      push(w.loop_cont, w.depth)
      wblock(w, body)
      let _ = pop(w.loop_brk)
      let _ = pop(w.loop_cont)
      op1(w, 11)
      w.depth -= 1
      lget(w, ti)
      i32c(w, 1)
      op1(w, 106)
      lset(w, ti)
      op2(w, 12, 0)
      op1(w, 11)
      w.depth -= 1
      op1(w, 11)
      w.depth -= 1
      // reset the hidden index so the loop works again if re-entered
      i32c(w, 0)
      lset(w, ti)
    }
    StmtKind.Return(value) {
      match value {
        some(v) { wexpr(w, v) }
        none { }
      }
      op1(w, 15)
    }
    StmtKind.Break {
      op1(w, 12)
      wu(w, w.depth - w.loop_brk[len(w.loop_brk) - 1])
    }
    StmtKind.Continue {
      op1(w, 12)
      wu(w, w.depth - w.loop_cont[len(w.loop_cont) - 1])
    }
    StmtKind.ExprStmt(e) {
      wexpr(w, e)
      if tk(e.ty) != K_UNIT && tk(e.ty) != K_NEVER { op1(w, 26) } // drop
    }
    StmtKind.Match(subject, arms) { wmatch(w, s, subject, arms) }
  }
}

fn wassign(w: WFn, s: Stmt, op: Str, target: Expr, value: Expr, line: Int) {
  let g = w.g
  let bop = substr(op, 0, len(op) - 1)
  match target.kind {
    ExprKind.Ident(_) {
      let li = w.lmap[target.num]
      if op == "=" {
        wexpr(w, value)
      } else {
        wcompound(w, bop, s.oty, fn() { lget(w, li) }, value, line)
      }
      lset(w, li)
    }
    ExprKind.Field(base, _) {
      let st = struct_idx(g, target.ref)
      let fi = target.num
      if op == "=" {
        wexpr(w, base)
        wexpr(w, value)
        gc2(w, 5, st, fi)
        return
      }
      let ts = wtmp(w, ref_type(st))
      wexpr(w, base)
      ltee(w, ts)
      wcompound(w, bop, s.oty, fn() {
        lget(w, ts)
        gc2(w, 2, st, fi)
      }, value, line)
      gc2(w, 5, st, fi)
    }
    ExprKind.Index(base, idx) {
      let elem = inner_of(base.ty)
      let lt = list_idx(g, elem)
      let at = array_idx(g, elem)
      if w.fast && target.fx >= 0 {
        // in the unchecked version of a loop
        let fx = target.fx
        lget(w, w.fast_data[fx])
        fast_index(w, fx)
        if op == "=" {
          wexpr(w, value)
        } else {
          wcompound(w, bop, s.oty, fn() {
            lget(w, w.fast_data[fx])
            fast_index(w, fx)
            gc1(w, g.native ? 120 : get_op(elem), at)
          }, value, line)
        }
        gc1(w, g.native ? 121 : 14, at)
        return
      }
      let ta = wtmp(w, ref_type(lt))
      let ti = wtmp(w, [W_I64])
      wexpr(w, base)
      lset(w, ta)
      wexpr(w, idx)
      lset(w, ti)
      if op == "=" {
        let tv = wtmp(w, vt(g, elem))
        wexpr(w, value)
        lset(w, tv)
        bounds_check(w, ti, ta, lt, -1, line)
        lget(w, ta)
        gc2(w, 2, lt, 0)
        lget(w, ti)
        op1(w, 167)
        lget(w, tv)
        gc1(w, 14, at)
        return
      }
      let tv = wtmp(w, vt(g, elem))
      let get = get_op(elem)
      wcompound(w, bop, s.oty, fn() {
        bounds_check(w, ti, ta, lt, -1, line)
        lget(w, ta)
        gc2(w, 2, lt, 0)
        lget(w, ti)
        op1(w, 167)
        gc1(w, get, at)
      }, value, line)
      lset(w, tv)
      // re-check: the right-hand side may have changed the array's length
      bounds_check(w, ti, ta, lt, -1, line)
      lget(w, ta)
      gc2(w, 2, lt, 0)
      lget(w, ti)
      op1(w, 167)
      lget(w, tv)
      gc1(w, 14, at)
    }
    _ { panic("wgen: invalid assignment target") }
  }
}

fn wmatch(w: WFn, s: Stmt, subject: Expr, arms: [Arm]) {
  let g = w.g
  let st = subject.ty
  let subj = wtmp(w, vt(g, st))
  wexpr(w, subject)
  lset(w, subj)
  op2(w, 2, 64)
  w.depth += 1
  let done = w.depth
  if s.mk == MK_RES {
    let rs = res_idx(g, inner_of(st))
    for a in arms {
      var is_wild = false
      var is_ok = false
      match a.pat {
        Pattern.Wild(_) { is_wild = true }
        Pattern.OkP(_, _) { is_ok = true }
        _ { }
      }
      if is_wild {
        wblock(w, a.body)
        continue
      }
      op2(w, 2, 64)
      w.depth += 1
      lget(w, subj)
      gc2(w, 2, rs, 0)
      op1(w, 209)
      if is_ok { op1(w, 69) }
      op2(w, 13, 0) // skip arm
      if a.locals[0] >= 0 {
        lget(w, subj)
        if is_ok { gc2(w, 2, rs, 1) } else { gc2(w, 2, rs, 0) }
        lset(w, w.lmap[a.locals[0]])
      }
      wblock(w, a.body)
      op1(w, 12)
      wu(w, w.depth - done)
      op1(w, 11)
      w.depth -= 1
    }
  } else if s.mk == MK_OPT {
    let it = inner_of(st)
    for a in arms {
      var is_wild = false
      var is_none = false
      match a.pat {
        Pattern.Wild(_) { is_wild = true }
        Pattern.NoneP(_) { is_none = true }
        _ { }
      }
      if is_wild {
        wblock(w, a.body)
        continue
      }
      op2(w, 2, 64)
      w.depth += 1
      lget(w, subj)
      op1(w, 209)
      if is_none { op1(w, 69) }
      op2(w, 13, 0) // skip arm
      if !is_none && a.locals[0] >= 0 {
        lget(w, subj)
        if !w_is_ref(g, it) { gc2(w, 2, box_idx(g, it), 0) }
        lset(w, w.lmap[a.locals[0]])
      }
      wblock(w, a.body)
      op1(w, 12)
      wu(w, w.depth - done)
      op1(w, 11)
      w.depth -= 1
    }
  } else {
    let en = unwrap(map_get(g.ck.enums, s.ename))
    var tag = subj
    if s.mk == MK_ENUM {
      tag = wtmp(w, [W_I32])
      lget(w, subj)
      gc2(w, 2, enum_base(g, en.name), 0)
      lset(w, tag)
    }
    for a in arms {
      var is_wild = false
      match a.pat {
        Pattern.Wild(_) { is_wild = true }
        _ { }
      }
      if is_wild {
        wblock(w, a.body)
        continue
      }
      op2(w, 2, 64)
      w.depth += 1
      lget(w, tag)
      i32c(w, a.tag)
      op3(w, 71, 13, 0)
      let fields = en.variants[a.tag].fields
      var any_bound = false
      for l in a.locals {
        if l >= 0 { any_bound = true }
      }
      if len(fields) > 0 && any_bound {
        let vi = variant_idx(g, en.name, a.tag)
        let tv = wtmp(w, ref_type(vi))
        lget(w, subj)
        op2(w, 251, 22)
        append(w.c, sleb(vi))
        lset(w, tv)
        for i in 0..len(a.locals) {
          if a.locals[i] >= 0 {
            lget(w, tv)
            gc2(w, 2, vi, i + 1)
            lset(w, w.lmap[a.locals[i]])
          }
        }
      }
      wblock(w, a.body)
      op1(w, 12)
      wu(w, w.depth - done)
      op1(w, 11)
      w.depth -= 1
    }
  }
  op1(w, 11)
  w.depth -= 1
}

// ---- functions and the module -----------------------------------------------

// f is a top-level function, or (with env_type >= 0) an anonymous function
// whose first wasm parameter is its closure and whose function type is env_ft.
fn wgen_fn(g: WGen, f: FnInfo, env_type: Int, env_ft: Int) -> WFunc {
  let n_params = len(f.params)
  var shift = 0
  if env_type >= 0 { shift = 1 }
  let c: [Int] = []
  let extra: [[Int]] = []
  let lmap: [Int] = []
  for id in 0..len(f.locals) {
    if id < n_params {
      push(lmap, id + shift)
    } else {
      push(lmap, n_params + shift + len(extra))
      let k = tk(f.locals[id])
      if k == K_ERR || k == K_NEVER || k == K_UNIT { push(extra, [W_I32]) } else { push(extra, vt(g, f.locals[id])) }
    }
  }
  let loop_brk: [Int] = []
  let loop_cont: [Int] = []
  let w = WFn(g: g, f: f, c: c, extra: extra, lmap: lmap, n_wasm_params: n_params + shift, env_type: env_type,
    lr_has: [false; len(f.locals)], lr_lo: [0; len(f.locals)], lr_hi: [0; len(f.locals)],
    loop_brk: loop_brk, loop_cont: loop_cont, x: -1, y: -1, r: -1, depth: 0, fast: false, fast_data: no_ints(),
    fast_base: no_ints(), fast_var: no_ints())
  if env_type >= 0 && len(f.captures) > 0 {
    // load the captured values from the closure into locals
    let te = wtmp(w, ref_type(env_type))
    lget(w, 0)
    op2(w, 251, 22)
    append(c, sleb(env_type))
    lset(w, te)
    for k in 0..len(f.captures) {
      lget(w, te)
      gc2(w, 2, env_type, k + 1)
      lset(w, lmap[f.captures[k].inner])
    }
  }
  wblock(w, f.decl.body)
  if tk(f.ret) != K_UNIT { op1(w, 0) } // all paths return (checked); keeps the validator happy
  if n_params + shift + len(extra) > 50000 && len(g.too_big) == 0 { g.too_big = f.name }
  op1(w, 11)
  if env_type >= 0 { return WFunc(name: f.name, ftype: -1, gc_type: env_ft, locals: extra, body: c) }
  let ptypes: [[Int]] = []
  for p in f.params { push(ptypes, vt(g, p.ty)) }
  let results: [[Int]] = []
  if tk(f.ret) != K_UNIT { push(results, vt(g, f.ret)) }
  return WFunc(name: f.name, ftype: ftype(g, ptypes, results), gc_type: -1, locals: extra, body: c)
}

// An import of the native back end's runtime, returning an i64.
fn add_import64(g: WGen, key: Str, name: Str, params: [[Int]], when: [Str]) {
  var used = false
  for i in when {
    if contains(g.intr, i) { used = true }
  }
  if !used { return }
  map_set(g.import_idx, key, len(g.imports))
  push(g.imports, WImport(name: name, ftype: ftype(g, params, [[W_I64]])))
}

fn add_import(g: WGen, key: Str, wasi_name: Str, params: [[Int]], when: [Str]) {
  var used = false
  for i in when {
    if contains(g.intr, i) { used = true }
  }
  if !used { return }
  map_set(g.import_idx, key, len(g.imports))
  push(g.imports, WImport(name: wasi_name, ftype: ftype(g, params, [[W_I32]])))
}

// Generates the WebAssembly module of a checked program. `files` are the user
// source files (index 0 is the root file). Fails with the name of a function
// that has more than 50000 local variables (the limit of WebAssembly engines).
fn generate_wasm(ck: Checker, files: [Str]) -> [Int]! { return generate_wasm_for(ck, files, false) }

// The module for the native back end: host intrinsics call the prelude's `__nat_...`
// functions (lib/native.ink), which reach the system through imports `ink_sys` and so on.
fn generate_wasm_native(ck: Checker, files: [Str]) -> [Int]! { return generate_wasm_for(ck, files, true) }

fn generate_wasm_for(ck: Checker, files: [Str], native: Bool) -> [Int]! {
  let gc_types: [[Int]] = []
  let func_types: [[Int]] = []
  let imports: [WImport] = []
  let funcs: [WFunc] = []
  let const_globals: [WGlobal] = []
  let data_segs: [Str] = []
  let func_refs: [Int] = []
  let intr: [Str] = []
  let g = WGen(ck: ck, gc_types: gc_types, type_cache: map_new(), func_types: func_types, func_type_keys: map_new(),
    imports: imports, import_idx: map_new(), funcs: funcs, fn_index: map_new(), helper_idx: map_new(),
    const_globals: const_globals, const_keys: map_new(), data_segs: data_segs, func_refs: func_refs, intr: intr, lambda_count: 0, data_len: 0, too_big: "",
    native: native, calls: no_strs(), call_at: no_ints())

  // Reachability: only functions reachable from `main` / `pub` functions are emitted.
  let reach: Map<Bool> = map_new()
  let work: [FnInfo] = []
  var has_pub = false
  for f in ck.fn_order {
    if !f.prelude && f.is_pub { has_pub = true }
  }
  for f in ck.fn_order {
    // a library (a program with `pub` functions) also exports the helpers a host
    // needs to create and read strings and arrays: __host_x is exported as ink_x
    if (!f.prelude && (f.name == "main" || f.is_pub)) || (has_pub && f.prelude && starts_with(f.name, "__host_")) {
      map_set(reach, f.name, true)
      push(work, f)
    }
  }
  var more = true
  while more {
    while len(work) > 0 {
      let f = pop(work)
      for callee in f.calls {
        if !map_has(reach, callee) {
          map_set(reach, callee, true)
          push(work, unwrap(map_get(ck.fns, callee)))
        }
      }
      if native {
        // an intrinsic with a native implementation brings that function in
        for i in f.intr {
          for pre in ["__nat_", "__natx_"] {
            let nat = pre + substr(i, 2, len(i))
            // (the end of a thread is called by the runtime, after the thread's function)
            for name in nat == "__natx_thread_start" ? [nat, "__natx_thread_end"] : [nat] {
              if !map_has(reach, name) && map_has(ck.fns, name) {
                map_set(reach, name, true)
                push(work, unwrap(map_get(ck.fns, name)))
              }
            }
          }
        }
      }
    }
    more = false
  }
  let live: [FnInfo] = []
  for f in ck.fn_order {
    if map_has(reach, f.name) {
      push(live, f)
      for i in f.intr { add_unique(intr, i) }
    }
  }

  // type 0: the string type, (array (mut i8))
  let str_idx = reserve_type(g, "str")
  g.gc_types[str_idx] = [94, 120, 1]

  // imports (capabilities)
  let i32 = [W_I32]
  add_import(g, "fd_write", "fd_write", [i32, i32, i32, i32], ["__fd_write", "__ffd_write"])
  add_import(g, "fd_read", "fd_read", [i32, i32, i32, i32], ["__fd_read", "__ffd_read"])
  add_import(g, "clock", "clock_time_get", [i32, [W_I64], i32], ["__clock", "__wall"])
  add_import(g, "path_open", "path_open", [i32, i32, i32, i32, i32, [W_I64], [W_I64], i32, i32], ["__path_open"])
  add_import(g, "fd_close", "fd_close", [i32], ["__fd_close"])
  add_import(g, "args_sizes", "args_sizes_get", [i32, i32], ["__args_sizes"])
  add_import(g, "args_get", "args_get", [i32, i32], ["__args_get"])
  add_import(g, "random", "random_get", [i32, i32], ["__random"])
  if native {
    let i64 = [W_I64]
    add_import64(g, "ink_sys", "ink_sys", [i64, i64, i64, i64, i64, i64, i64], ["__sys"])
    add_import64(g, "ink_win", "ink_win", [i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64], ["__win"])
    add_import64(g, "ink_mem_addr", "ink_mem_addr", [i64], ["__mem_addr"])
    add_import64(g, "ink_native_flags", "ink_native_flags", no_locals(), ["__native_flags"])
    add_import64(g, "ink_heap_bytes", "ink_heap_bytes", no_locals(), ["__heap_bytes"])
    add_import64(g, "ink_argv_block", "ink_argv_block", no_locals(), ["__argv_block"])
    add_import64(g, "ink_str_addr", "ink_str_addr", [ref_type(0)], ["__str_addr"])
    add_import64(g, "ink_state_addr", "ink_state_addr", no_locals(), ["__state_addr"])
    add_import64(g, "ink_dl_sym", "ink_dl_sym", [i64], ["__dl_sym"])
    for p in ["__lock", "__unlock", "__wake"] { add_import64(g, "ink" + substr(p, 1, len(p)), "ink" + substr(p, 1, len(p)), no_locals(), [p]) }
    for p in ["__wait", "__spawn", "__release_pages", "__blob_free"] { add_import64(g, "ink" + substr(p, 1, len(p)), "ink" + substr(p, 1, len(p)), [i64], [p]) }
    // intrinsics with a reference (any value, copied by the runtime)
    let anyref = [99, 110]
    add_import64(g, "ink_thread_start", "ink_thread_start", [anyref], ["__thread_start"])
    add_import64(g, "ink_chan_send", "ink_chan_send", [i64, anyref], ["__chan_send"])
    add_import64(g, "ink_chan_recv", "ink_chan_recv", [i64, i64, anyref], ["__chan_recv"])
    add_import64(g, "ink_chan_recv_any", "ink_chan_recv_any", [i64, i64, i64, anyref], ["__chan_recv_any"])
    add_import64(g, "ink_call_ptr", "ink_call_ptr", [i64, i64, i64, i64, i64, i64, i64, i64, i64], ["__call_ptr"])
    for p in ["__poke8", "__poke32", "__poke64"] {
      if contains(g.intr, p) {
        let key = "ink" + substr(p, 1, len(p))
        map_set(g.import_idx, key, len(g.imports))
        push(g.imports, WImport(name: key, ftype: ftype(g, [i64, i64], no_locals())))
      }
    }
    add_import64(g, "ink_peek8", "ink_peek8", [i64], ["__peek8"])
    add_import64(g, "ink_peek32", "ink_peek32", [i64], ["__peek32"])
    add_import64(g, "ink_peek64", "ink_peek64", [i64], ["__peek64"])
  }
  if contains(intr, "__exit") {
    map_set(g.import_idx, "proc_exit", len(g.imports))
    push(g.imports, WImport(name: "proc_exit", ftype: ftype(g, [i32], no_locals())))
  }

  // functions
  for i in 0..len(live) {
    map_set(g.fn_index, live[i].name, len(g.imports) + i)
    push(g.funcs, placeholder_func())
  }
  for i in 0..len(live) { g.funcs[i] = wgen_fn(g, live[i], -1, -1) }

  if len(g.too_big) > 0 { return err(g.too_big) }

  // start function: allocates the shared heap constants
  var start_idx = -1
  if len(g.const_globals) > 0 {
    let b: [Int] = []
    for i in 0..len(g.const_globals) {
      append(b, g.const_globals[i].init)
      push(b, 36)
      append(b, uleb(2 + i))
    }
    push(b, 11)
    start_idx = len(g.imports) + len(g.funcs)
    push(g.funcs, WFunc(name: "__init", ftype: ftype(g, no_locals(), no_locals()), gc_type: -1, locals: no_locals(), body: b))
  }

  // ---- assemble the module ----
  let out = [0, 97, 115, 109, 1, 0, 0, 0]
  let n_gc = len(g.gc_types)
  let ts = uleb(1 + len(g.func_types))
  push(ts, 78)
  append(ts, uleb(n_gc))
  for t in g.gc_types { append(ts, t) }
  for t in g.func_types { append(ts, t) }
  append(out, section(1, ts))
  let wasi = "wasi_snapshot_preview1"
  if len(g.imports) > 0 {
    let s = uleb(len(g.imports))
    for im in g.imports {
      append(s, wname(wasi))
      append(s, wname(im.name))
      push(s, 0)
      append(s, uleb(n_gc + im.ftype))
    }
    append(out, section(2, s))
  }
  let fs = uleb(len(g.funcs))
  for f in g.funcs {
    if f.gc_type >= 0 { append(fs, uleb(f.gc_type)) } else { append(fs, uleb(n_gc + f.ftype)) }
  }
  append(out, section(3, fs))
  append(out, section(5, [1, 1, 1, 1])) // memory: exactly 1 page
  let gs = uleb(2 + len(g.const_globals))
  append(gs, [W_I32, 1, 65, 0, 11, W_I32, 1, 65, 0, 11])
  for cg in g.const_globals {
    append(gs, cg.vtype)
    push(gs, 1)
    push(gs, 208)
    append(gs, cg.heap)
    push(gs, 11)
  }
  append(out, section(6, gs))
  let ex: [Int] = []
  var n_exports = 3
  append(ex, wname("memory"))
  append(ex, [2, 0])
  append(ex, wname("__trap_kind"))
  append(ex, [3, 0])
  append(ex, wname("__trap_line"))
  append(ex, [3, 1])
  for f in live {
    if f.prelude {
      if starts_with(f.name, "__host_") {
        append(ex, wname("ink_" + substr(f.name, 7, len(f.name))))
        push(ex, 0)
        append(ex, uleb(unwrap(map_get(g.fn_index, f.name))))
        n_exports += 1
      }
      continue
    }
    if f.name == "main" {
      append(ex, wname("_start"))
      push(ex, 0)
      append(ex, uleb(unwrap(map_get(g.fn_index, "main"))))
      n_exports += 1
    } else if f.is_pub {
      append(ex, wname(f.name))
      push(ex, 0)
      append(ex, uleb(unwrap(map_get(g.fn_index, f.name))))
      n_exports += 1
    }
  }
  let es = uleb(n_exports)
  append(es, ex)
  append(out, section(7, es))
  if start_idx >= 0 { append(out, section(8, uleb(start_idx))) }
  if len(g.func_refs) > 0 {
    // declarative element segment: makes ref.func legal for these functions
    let s = [1, 3, 0]
    append(s, uleb(len(g.func_refs)))
    for i in g.func_refs { append(s, uleb(i)) }
    append(out, section(9, s))
  }
  if len(g.data_segs) > 0 { append(out, section(12, [1])) }
  let cs = uleb(len(g.funcs))
  for f in g.funcs {
    let body = uleb(len(f.locals))
    for l in f.locals {
      push(body, 1)
      append(body, l)
    }
    append(body, f.body)
    append(cs, uleb(len(body)))
    append(cs, body)
  }
  append(out, section(10, cs))
  if len(g.data_segs) > 0 {
    let s = [1, 1]
    append(s, uleb(g.data_len))
    for seg in g.data_segs { append_str(s, seg) }
    append(out, section(11, s))
  }
  // name section (function names -> readable stack traces)
  let sub = uleb(len(g.imports) + len(g.funcs))
  for i in 0..len(g.imports) {
    append(sub, uleb(i))
    append(sub, wname(g.imports[i].name))
  }
  for i in 0..len(g.funcs) {
    append(sub, uleb(len(g.imports) + i))
    append(sub, wname(g.funcs[i].name))
  }
  let ns = wname("name")
  push(ns, 1)
  append(ns, uleb(len(sub)))
  append(ns, sub)
  append(out, section(0, ns))

  // metadata for the host: declared capabilities and source file names (for trap locations)
  let caps: [Str] = []
  if contains(intr, "__fd_write") || contains(intr, "__fd_read") { push(caps, "io") }
  if contains(intr, "__path_open") { push(caps, "fs") }
  if contains(intr, "__clock") || contains(intr, "__wall") { push(caps, "time") }
  if contains(intr, "__args_sizes") || contains(intr, "__exit") { push(caps, "env") }
  if contains(intr, "__random") { push(caps, "rand") }
  let caps_sec = wname("ink.caps")
  append_str(caps_sec, join(caps, ","))
  append(out, section(0, caps_sec))
  let names: [Str] = []
  for f in files { push(names, json_str(f)) }
  let files_sec = wname("ink.files")
  append_str(files_sec, "[" + join(names, ",") + "]")
  append(out, section(0, files_sec))
  if native && len(g.calls) > 0 {
    // call sites: function index, offset in its body, location
    let by_name: Map<Int> = map_new()
    for i in 0..len(g.funcs) { map_set(by_name, g.funcs[i].name, len(g.imports) + i) }
    let calls_sec = wname("ink.calls")
    let body: [Int] = []
    var n = 0
    for k in 0..len(g.calls) {
      match map_get(by_name, g.calls[k]) {
        some(fi) {
          append(body, uleb(fi))
          append(body, uleb(g.call_at[2 * k]))
          append(body, uleb(g.call_at[2 * k + 1]))
          n += 1
        }
        none { }
      }
    }
    append(calls_sec, uleb(n))
    append(calls_sec, body)
    append(out, section(0, calls_sec))
  }
  return ok(out)
}

fn no_strs() -> [Str] {
  let s: [Str] = []
  return s
}

fn no_ints() -> [Int] {
  let s: [Int] = []
  return s
}
