// Reads a WebAssembly module (the GC proposal subset that wgen.ink writes) into
// tables for the native back end. Function bodies stay as bytes: the translator
// decodes their instructions as it goes.

// value types: numeric codes as in the binary format; every reference is VT_REF
const VT_I32: Int = 127
const VT_I64: Int = 126
const VT_F32: Int = 125
const VT_F64: Int = 124
const VT_REF: Int = 1
// packed storage types (array and struct fields only)
const VT_I8: Int = 120
const VT_I16: Int = 119

// composite type kinds
const WT_FUNC: Int = 0
const WT_STRUCT: Int = 1
const WT_ARRAY: Int = 2

struct WTy {
  kind: Int,
  params: [Int],          // func: parameter value types
  results: [Int],         // func: result value types
  fields: [Int],          // struct: field storage types; array: one element type
  super: Int              // declared supertype, or -1
}

struct WGlobalDef { vtype: Int, init: [Int] }   // init: the constant expression's bytes (without end)

struct WBody { locals: [Int], code: [Int], start: Int }   // code[start..] are the instructions

struct WModule {
  types: [WTy],
  imports: [Str],         // names of imported functions (module "wasi_snapshot_preview1")
  import_types: [Int],
  func_types: [Int],      // type index of each defined function
  globals: [WGlobalDef],
  exports: Map<Int>,      // exported function name -> function index
  start: Int,             // start function index or -1
  bodies: [WBody],
  data: [Int],            // the one passive data segment, or empty
  names: IntMap<Str>,     // function index -> name (name section)
  calls: [Int]            // call sites (ink.calls): function index, body offset, location, ...
}

struct WReader { b: [Int], var p: Int }

fn r_byte(r: WReader) -> Int {
  let v = r.b[r.p]
  r.p += 1
  return v
}

fn r_uleb(r: WReader) -> Int {
  var result = 0
  var shift = 0
  while true {
    let byte = r_byte(r)
    result = result | ((byte & 127) << shift)
    shift += 7
    if byte < 128 { break }
  }
  return result
}

fn r_sleb(r: WReader) -> Int {
  var result = 0
  var shift = 0
  var byte = 128
  while byte >= 128 {
    byte = r_byte(r)
    if shift < 64 { result = result | ((byte & 127) << shift) }
    shift += 7
  }
  if shift < 64 && (byte & 64) != 0 { result = result | (-1 << shift) }
  return result
}

fn r_name(r: WReader) -> Str {
  let n = r_uleb(r)
  let out: [Int] = []
  for _ in 0..n { push(out, r_byte(r)) }
  return from_bytes(out)
}

// A heap type after 0x63 / 0x64: a type index (s33) or an abstract type byte.
fn r_heaptype(r: WReader) {
  let _ = r_sleb(r)
}

// A value or storage type: numeric codes stay; references become VT_REF.
fn r_valtype(r: WReader) -> Int {
  let c = r_byte(r)
  if c == 99 || c == 100 {
    r_heaptype(r)
    return VT_REF
  }
  if c >= 105 && c <= 115 { return VT_REF } // abstract reference shorthands (funcref, anyref, ...)
  return c
}

fn r_vec_valtypes(r: WReader) -> [Int] {
  let n = r_uleb(r)
  let out: [Int] = []
  for _ in 0..n { push(out, r_valtype(r)) }
  return out
}

fn r_comptype(r: WReader, super: Int) -> WTy {
  let form = r_byte(r)
  let none_: [Int] = []
  if form == 96 {
    let ps = r_vec_valtypes(r)
    let rs = r_vec_valtypes(r)
    return WTy(kind: WT_FUNC, params: ps, results: rs, fields: none_, super: super)
  }
  if form == 95 {
    let n = r_uleb(r)
    let fs: [Int] = []
    for _ in 0..n {
      push(fs, r_valtype(r))
      let _ = r_byte(r) // mutability
    }
    return WTy(kind: WT_STRUCT, params: none_, results: none_, fields: fs, super: super)
  }
  if form == 94 {
    let t = r_valtype(r)
    let _ = r_byte(r)
    return WTy(kind: WT_ARRAY, params: none_, results: none_, fields: [t], super: super)
  }
  panic("wasm_read: unknown composite type " + Str(form))
}

fn r_subtype(r: WReader, types: [WTy]) {
  let c = r.b[r.p]
  if c == 80 || c == 79 {
    r.p += 1
    let n = r_uleb(r)
    var super = -1
    for _ in 0..n { super = r_uleb(r) }
    push(types, r_comptype(r, super))
  } else {
    push(types, r_comptype(r, -1))
  }
}

// The bytes of a constant expression up to (not including) its `end`.
fn r_const_expr(r: WReader) -> [Int] {
  let start = r.p
  // the expressions wgen writes: i32/i64/f64.const, ref.null, global.get, ref.func,
  // and GC allocations of constants; find the matching end by decoding immediates
  while r.b[r.p] != 11 { skip_instr(r) }
  let out = slice(r.b, start, r.p)
  r.p += 1
  return out
}

// Skips one instruction of a constant expression (only the forms wgen uses there).
fn skip_instr(r: WReader) {
  let op = r_byte(r)
  if op == 65 || op == 66 {
    let _ = r_sleb(r)
  } else if op == 68 {
    r.p += 8
  } else if op == 35 || op == 210 {
    let _ = r_uleb(r)
  } else if op == 208 {
    r_heaptype(r)
  } else if op == 251 {
    let sub = r_uleb(r)
    if sub == 0 || sub == 1 || sub == 6 || sub == 7 {
      let _ = r_uleb(r)
    } else if sub == 8 || sub == 9 {
      let _ = r_uleb(r)
      let _ = r_uleb(r)
    } else {
      panic("wasm_read: GC instruction " + Str(sub) + " in a constant expression")
    }
  } else {
    panic("wasm_read: instruction " + Str(op) + " in a constant expression")
  }
}

fn read_module(bytes: [Int]) -> WModule {
  let r = WReader(b: bytes, p: 8)
  let types: [WTy] = []
  let imports: [Str] = []
  let import_types: [Int] = []
  let func_types: [Int] = []
  let globals: [WGlobalDef] = []
  let exports: Map<Int> = map_new()
  let bodies: [WBody] = []
  let data: [Int] = []
  let names: IntMap<Str> = imap_new()
  let calls: [Int] = []
  var start = -1
  var data_out = data
  while r.p < len(bytes) {
    let id = r_byte(r)
    let size = r_uleb(r)
    let end = r.p + size
    if id == 1 {
      let n = r_uleb(r)
      for _ in 0..n {
        if r.b[r.p] == 78 {
          r.p += 1
          let m = r_uleb(r)
          for _ in 0..m { r_subtype(r, types) }
        } else {
          r_subtype(r, types)
        }
      }
    } else if id == 2 {
      let n = r_uleb(r)
      for _ in 0..n {
        let _ = r_name(r)
        push(imports, r_name(r))
        let kind = r_byte(r)
        if kind != 0 { panic("wasm_read: only function imports are supported") }
        push(import_types, r_uleb(r))
      }
    } else if id == 3 {
      let n = r_uleb(r)
      for _ in 0..n { push(func_types, r_uleb(r)) }
    } else if id == 6 {
      let n = r_uleb(r)
      for _ in 0..n {
        let vt = r_valtype(r)
        let _ = r_byte(r)
        push(globals, WGlobalDef(vtype: vt, init: r_const_expr(r)))
      }
    } else if id == 7 {
      let n = r_uleb(r)
      for _ in 0..n {
        let name = r_name(r)
        let kind = r_byte(r)
        let idx = r_uleb(r)
        if kind == 0 { map_set(exports, name, idx) }
      }
    } else if id == 8 {
      start = r_uleb(r)
    } else if id == 10 {
      let n = r_uleb(r)
      for _ in 0..n {
        let sz = r_uleb(r)
        let fend = r.p + sz
        let groups = r_uleb(r)
        let locals: [Int] = []
        for _ in 0..groups {
          let count = r_uleb(r)
          let vt = r_valtype(r)
          for _ in 0..count { push(locals, vt) }
        }
        push(bodies, WBody(locals: locals, code: bytes, start: r.p))
        r.p = fend
      }
    } else if id == 11 {
      let n = r_uleb(r)
      for _ in 0..n {
        let flag = r_uleb(r)
        if flag != 1 { panic("wasm_read: only passive data segments are supported") }
        let len_ = r_uleb(r)
        data_out = slice(bytes, r.p, r.p + len_)
        r.p += len_
      }
    } else if id == 0 {
      let name = r_name(r)
      if name == "ink.calls" {
        let count = r_uleb(r)
        for _ in 0..3 * count { push(calls, r_uleb(r)) }
      }
      if name == "name" {
        while r.p < end {
          let sub = r_byte(r)
          let sz = r_uleb(r)
          let sub_end = r.p + sz
          if sub == 1 {
            let count = r_uleb(r)
            for _ in 0..count {
              let idx = r_uleb(r)
              imap_set(names, idx, r_name(r))
            }
          }
          r.p = sub_end
        }
      }
    }
    r.p = end
  }
  return WModule(types: types, imports: imports, import_types: import_types, func_types: func_types,
    globals: globals, exports: exports, start: start, bodies: bodies, data: data_out, names: names, calls: calls)
}
