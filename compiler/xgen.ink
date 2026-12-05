// The native back end: translates the WebAssembly module that wgen.ink makes into
// x86-64 machine code and writes a Windows (PE) or Linux (ELF) executable. No C
// compiler, assembler or linker is involved.
//
// Translation is direct: every WebAssembly local and operand-stack position has a
// slot in the machine stack frame, and each instruction loads its operands from
// slots into registers, computes, and stores the result. References are pointers
// to heap objects:
//
//   header (8 bytes): type index (low 32 bits)
//   struct: header, then each field in 8 bytes
//   array:  header, length (8 bytes), then the elements (1, 2 or 8 bytes each)
//
// Calls pass arguments in the caller's outgoing area at [rsp], results in rax.
import "wasm_read.ink"
import "x64.ink"
import "a64.ink"
import "xa64.ink"
import "exe.ink"
import "xrt.ink"
import "xgc.ink"
import "xthr.ink"

const OS_LINUX: Int = 0
const OS_WINDOWS: Int = 1

// The thread context block: one per thread, its address always in R15. It holds what
// each thread has for itself: the scratch (linear) memory, WebAssembly globals 0 and 1
// (the trap kind and line), the stack limits and the collector's state.
const TCB_MEM: Int = 0
const TCB_G0: Int = 65536
const TCB_LIMIT: Int = 65552           // the lowest stack address code may reach
const TCB_TOP: Int = 65560             // where the thread's stack starts (its highest address)
const TCB_FREE: Int = 65568            // free list per size class (24 x 8)
const TCB_SINCE: Int = 65760           // bytes allocated since the last collection
const TCB_GCLIMIT: Int = 65768
const TCB_LIVE: Int = 65776
const TCB_OVER: Int = 65784            // the mark stack overflowed
const TCB_MSTACK: Int = 65792          // the mark stack: start, end
const TCB_MEND: Int = 65800
const TCB_SLOT: Int = 65808            // the thread's number (0: main)
const TCB_SIZE: Int = 65856

// a control frame: block, loop, if, or the function body itself
const CK_BLOCK: Int = 0
const CK_LOOP: Int = 1
const CK_IF: Int = 2
const CK_FUNC: Int = 3

struct Ctl {
  kind: Int,
  label: Int,             // the branch target (end of a block or if, start of a loop)
  else_l: Int,            // if: the start of the else part
  height: Int,            // operand stack height below the block's parameters
  nparams: Int,
  nresults: Int,
  targeted: Bool,         // some branch goes to the label
  alive_in: Bool,         // if: whether the code before it was reachable
  has_else: Bool,
  keep: [VE]              // block, if: the entries below it that stay as they are inside it (a
  // local it does not change, a constant); VK_SLOT for the others
}

// Where the value of an operand-stack entry is while code is generated. Values stay in
// registers, as constants or as references to a local until an instruction needs them
// or a join point (a branch, a call, a label) puts every entry into its frame slot.
const VK_SLOT: Int = 0     // in its frame slot
const VK_REG: Int = 1      // in register r
const VK_IMM: Int = 2      // the constant v
const VK_LOCAL: Int = 3    // the value local v has now
const VK_FLAGS: Int = 4    // 1 if condition v holds after the last comparison, else 0
const VK_XREG: Int = 5     // a double in register xmm r

struct VE { kind: Int, r: Int, v: Int }

struct XFn {
  np: Int,                // parameters
  nl: Int,                // all locals, parameters included
  d: Int,                 // current operand stack depth
  max_d: Int,
  max_out: Int,           // largest outgoing argument area (slots)
  alive: Bool,
  ctls: [Ctl],
  epilogue: Int,
  nresults: Int,
  calls: IntMap<Int>,     // body offset of a call -> its location (for the call path of a trap)
  body_start: Int,
  vs: [VE],               // the operand stack entries (as many as d)
  lreg: [Int],            // the register that holds each local, or -1 (it is in the frame);
  // XREG_BASE + k for a double in xmm k
  saved: [Int]            // the callee-saved registers this function uses (XREG_BASE + k: xmm k)
}

// a local kept in an xmm register has lreg XREG_BASE + k
const XREG_BASE: Int = 32

fn is_xloc(f: XFn, i: Int) -> Bool { return f.lreg[i] >= XREG_BASE }

fn xfn_new(np: Int, nl: Int, nresults: Int, epilogue: Int) -> XFn {
  let ctls: [Ctl] = []
  return XFn(np: np, nl: nl, d: 0, max_d: 0, max_out: 0, alive: true, ctls: ctls, epilogue: epilogue, nresults: nresults,
    calls: imap_new(), body_start: 0, vs: no_ves(), lreg: [-1; nl], saved: no_ints())
}

// ---- frame addressing ----------------------------------------------------------

fn loc_disp(f: XFn, i: Int) -> Int {
  if i < f.np { return 16 + 8 * i }
  return -8 * (1 + i - f.np)
}

fn slot(f: XFn, k: Int) -> Int { return -8 * (1 + (f.nl - f.np) + len(f.saved) + k) }

// where saved register j is kept during the function
fn save_disp(f: XFn, j: Int) -> Int { return -8 * (1 + (f.nl - f.np) + j) }

fn push_d(f: XFn) {
  f.d += 1
  if f.d > f.max_d { f.max_d = f.d }
}

// rax = top slot (k from the top: 0 is the top)
fn ld(x: XGen, f: XFn, r: Int, k: Int) { load(x.a, r, RBP, slot(f, f.d - 1 - k)) }
fn st(x: XGen, f: XFn, k: Int, r: Int) { store(x.a, RBP, slot(f, f.d - 1 - k), r) }

// ---- block types ---------------------------------------------------------------

// (params, results) of a block type at r.p, advancing past it
fn blocktype(x: XGen, r: WReader) -> (Int, Int) {
  let c = r.b[r.p]
  if c == 64 {
    r.p += 1
    return (0, 0)
  }
  if c == 99 || c == 100 || (c >= 105 && c <= 127) {
    let _ = r_valtype(r)
    return (0, 1)
  }
  let t = r_sleb(r)
  let ft = x.m.types[t]
  return (len(ft.params), len(ft.results))
}

// ---- branches ------------------------------------------------------------------

fn arity(c: Ctl) -> Int {
  if c.kind == CK_LOOP { return c.nparams }
  return c.nresults
}

// Moves the top n values to the target height and jumps to the frame's label.
fn branch_to(x: XGen, f: XFn, depth: Int) {
  let i = len(f.ctls) - 1 - depth
  let c = f.ctls[i]
  if c.kind == CK_FUNC {
    if f.nresults > 0 { ld(x, f, RAX, 0) }
    jmp(x.a, f.epilogue)
    return
  }
  let n = arity(c)
  if c.height + n != f.d {
    for k in 0..n {
      load(x.a, RAX, RBP, slot(f, f.d - n + k))
      store(x.a, RBP, slot(f, c.height + k), RAX)
    }
  }
  f.ctls[i].targeted = true
  jmp(x.a, c.label)
}

// ---- traps and checks ------------------------------------------------------------

// jumps to the trap for a failed machine-level check (null reference, bounds, cast)
fn trap_if(x: XGen, cc: Int, kind: Int) {
  jcc(x.a, cc, x.trap_labels[kind])
}

fn null_check(x: XGen, r: Int) {
  test_rr(x.a, r, r)
  trap_if(x, CC_E, XT_NULL)
}

// element size of array type t: 1, 2 or 8
fn elem_size(x: XGen, t: Int) -> Int {
  let e = x.m.types[t].fields[0]
  if e == VT_I8 { return 1 }
  if e == VT_I16 { return 2 }
  return 8
}

// ---- the translator --------------------------------------------------------------

fn xgen_func(x: XGen, fi: Int) {
  let defi = fi - len(x.m.imports)
  let ft = x.m.types[x.m.func_types[defi]]
  let body = x.m.bodies[defi]
  let np = len(ft.params)
  let nl = np + len(body.locals)
  let a = x.a
  place(a, x.fn_labels[fi])
  push(x.fn_starts, a_pos(a))
  let epilogue = new_label(a)
  let f = xfn_new(np, nl, len(ft.results), epilogue)
  f.body_start = body.start
  // the most used locals live in registers the code it calls keeps: doubles in xmm6..xmm11
  // (the runtime uses no xmm register, Windows keeps xmm6..15, and calls into C libraries on
  // Linux save them), the others (at most 4) in RBX, R12, R13 and R14
  let counts = count_locals(x, body, nl)
  let is_f64 = [false; nl]
  for i in 0..nl {
    if i < np { is_f64[i] = ft.params[i] == VT_F64 } else { is_f64[i] = body.locals[i - np] == VT_F64 }
  }
  for k in 0..6 {
    var best = -1
    for i in 0..nl {
      if is_f64[i] && f.lreg[i] < 0 && counts[i] >= 3 && (best < 0 || counts[i] > counts[best]) { best = i }
    }
    if best >= 0 {
      f.lreg[best] = XREG_BASE + 6 + k
      push(f.saved, XREG_BASE + 6 + k)
    }
  }
  // AArch64 has four more registers that nothing else uses (x24..x27, kept by C code too)
  let pool = x.a.arch == ARCH_A64 ? [RBX, R12, R13, R14, A_L24, A_L25, A_L26, A_L27] : [RBX, R12, R13, R14]
  var ng = 0
  for _ in 0..len(pool) {
    var best = -1
    for i in 0..nl {
      if f.lreg[i] < 0 && counts[i] >= 3 && (best < 0 || counts[i] > counts[best]) { best = i }
    }
    if best >= 0 {
      f.lreg[best] = pool[ng]
      push(f.saved, pool[ng])
      ng += 1
    }
  }
  var k = 0
  while k < len(x.m.calls) {
    if x.m.calls[k] == fi { imap_set(f.calls, x.m.calls[k + 1], x.m.calls[k + 2]) }
    k += 3
  }
  // prologue: frame, stack check, zeroed locals
  push_r(a, RBP)
  mov_rr(a, RBP, RSP)
  var frame_at = 0
  if a.arch == ARCH_A64 {
    // movz x16, #lo; movk x16, #hi, lsl 16; sub x28, x28, x16 (patched below)
    frame_at = a_pos(a)
    a_ins(a, 0xD2800000 | A_X16)
    a_ins(a, 0xF2A00000 | A_X16)
    a_ins(a, 0xCB000000 | (A_X16 << 16) | (28 << 5) | 28)
  } else {
    a_byte(a, 72)
    a_byte(a, 129)
    a_byte(a, 236)
    frame_at = a_pos(a)
    a_u32(a, 0)
  }
  alu_rm(a, ALU_CMP, RSP, R15, TCB_LIMIT)
  trap_if(x, CC_B, XT_STACK)
  for j in 0..len(f.saved) {
    let sr = f.saved[j]
    if sr >= XREG_BASE { movsd_store(a, RBP, save_disp(f, j), sr - XREG_BASE) } else { store(a, RBP, save_disp(f, j), sr) }
  }
  if nl > np {
    mov_ri(a, RAX, 0)
    for i in np..nl {
      if is_xloc(f, i) { movq_xr(a, f.lreg[i] - XREG_BASE, RAX) }
      else if f.lreg[i] >= 0 { mov_rr(a, f.lreg[i], RAX) }
      else { store(a, RBP, loc_disp(f, i), RAX) }
    }
  }
  for i in 0..np {
    if is_xloc(f, i) { movsd_load(a, f.lreg[i] - XREG_BASE, RBP, loc_disp(f, i)) }
    else if f.lreg[i] >= 0 { load(a, f.lreg[i], RBP, loc_disp(f, i)) }
  }
  push(f.ctls, Ctl(kind: CK_FUNC, label: epilogue, else_l: -1, height: 0, nparams: 0, nresults: len(ft.results),
    targeted: false, alive_in: true, has_else: false, keep: no_ves()))
  let r = WReader(b: body.code, p: body.start)
  xgen_body(x, f, r)
  // frame size: locals, operand stack, outgoing arguments; a multiple of 16
  let size = align_up(8 * ((nl - np) + len(f.saved) + f.max_d + f.max_out + 1), 16)
  if a.arch == ARCH_A64 {
    or_u32(a.code, frame_at, (size & 0xFFFF) << 5)
    or_u32(a.code, frame_at + 4, ((size >> 16) & 0xFFFF) << 5)
  } else {
    patch_u32(a.code, frame_at, size)
  }
  place(a, epilogue)
  for j in 0..len(f.saved) {
    let sr = f.saved[j]
    if sr >= XREG_BASE { movsd_load(a, sr - XREG_BASE, RBP, save_disp(f, j)) } else { load(a, sr, RBP, save_disp(f, j)) }
  }
  mov_rr(a, RSP, RBP)
  pop_r(a, RBP)
  ret(a)
}

fn xgen_body(x: XGen, f: XFn, r: WReader) {
  let a = x.a
  while len(f.ctls) > 0 {
    let op = r_byte(r)
    // structured control is followed even in unreachable code
    if op == 2 || op == 3 || op == 4 {
      let (bp, br) = blocktype(x, r)
      let c = Ctl(kind: CK_BLOCK, label: new_label(a), else_l: -1, height: f.d - bp, nparams: bp, nresults: br,
        targeted: false, alive_in: f.alive, has_else: false, keep: no_ves())
      if op == 3 {
        c.kind = CK_LOOP
        if f.alive { flush(x, f) }
        place(a, c.label)
      } else if op == 4 {
        c.kind = CK_IF
        c.else_l = new_label(a)
        if f.alive {
          vs_sync(f)
          let e = f.vs[f.d - 1]
          if e.kind == VK_FLAGS {
            let _ = vs_pop(f)
            c.height = f.d - bp
            c.keep = flush_keep(x, f, r, c.height)
            jcc(a, e.v ^ 1, c.else_l)
          } else {
            pop_to(x, f, RAX)
            c.height = f.d - bp
            c.keep = flush_keep(x, f, r, c.height)
            test_rr32(a, RAX, RAX)
            jcc(a, CC_E, c.else_l)
          }
        } else {
          c.height = f.d - bp
        }
      } else if f.alive {
        c.keep = flush_keep(x, f, r, c.height)
      }
      push(f.ctls, c)
      continue
    }
    if op == 5 {
      let i = len(f.ctls) - 1
      let c = f.ctls[i]
      if f.alive {
        flush_above(x, f, c.keep)
        f.ctls[i].targeted = true
        jmp(a, c.label)
      }
      place(a, c.else_l)
      f.ctls[i].has_else = true
      f.d = c.height + c.nparams
      f.vs = no_ves()
      vs_sync(f)
      restore_keep(f, c.keep)
      f.alive = c.alive_in
      continue
    }
    if op == 11 {
      if f.alive { flush_above(x, f, f.ctls[len(f.ctls) - 1].keep) }
      let c = pop(f.ctls)
      if c.kind == CK_FUNC {
        if f.alive && f.nresults > 0 { ld(x, f, RAX, 0) }
        continue
      }
      if c.kind == CK_IF && !c.has_else {
        place(a, c.else_l)
      }
      if c.kind != CK_LOOP { place(a, c.label) }
      f.alive = f.alive || c.targeted || (c.kind == CK_IF && !c.has_else && c.alive_in)
      f.d = c.height + c.nresults
      if f.d > f.max_d { f.max_d = f.d }
      f.vs = no_ves()
      vs_sync(f)
      restore_keep(f, c.keep)
      continue
    }
    if !f.alive {
      skip_op(x, r, op)
      continue
    }
    if xgen_simple(x, f, r, op) { continue }
    flush(x, f)
    xgen_op(x, f, r, op)
    // (what it left on the stack is in the slots)
    f.vs = no_ves()
    vs_sync(f)
  }
}

// Skips the immediates of an instruction in unreachable code.
fn skip_op(x: XGen, r: WReader, op: Int) {
  if op == 12 || op == 13 || op == 16 || op == 20 || (op >= 32 && op <= 36) || op == 210 || (op >= 197 && op <= 199) {
    let _ = r_uleb(r)
  } else if op == 65 || op == 66 {
    let _ = r_sleb(r)
  } else if op == 68 {
    r.p += 8
  } else if op >= 40 && op <= 62 {
    let _ = r_uleb(r)
    let _ = r_uleb(r)
  } else if op == 208 {
    r_heaptype(r)
  } else if op == 251 {
    let sub = r_uleb(r)
    if sub == 0 || sub == 1 || sub == 6 || sub == 7 || (sub >= 11 && sub <= 14) || sub == 16 || sub == 120 || sub == 121 {
      let _ = r_uleb(r)
    } else if (sub >= 2 && sub <= 5) || (sub >= 8 && sub <= 10) || (sub >= 17 && sub <= 19) {
      let _ = r_uleb(r)
      let _ = r_uleb(r)
    } else if sub >= 20 && sub <= 23 {
      r_heaptype(r)
    }
  } else if op == 14 {
    let n = r_uleb(r)
    for _ in 0..n + 1 { let _ = r_uleb(r) }
  }
}

fn bin_load(x: XGen, f: XFn) {
  ld(x, f, RAX, 1)
  ld(x, f, RCX, 0)
  f.d -= 1
}

fn cmp32(x: XGen, f: XFn, cc: Int) {
  bin_load(x, f)
  alu_rr32(x.a, ALU_CMP, RAX, RCX)
  setcc(x.a, cc, RAX)
  st(x, f, 0, RAX)
}

fn cmp64(x: XGen, f: XFn, cc: Int) {
  bin_load(x, f)
  cmp_rr(x.a, RAX, RCX)
  setcc(x.a, cc, RAX)
  st(x, f, 0, RAX)
}

// f64 comparison: lt/le swap the operands so that "above" tests are NaN-safe
fn cmpf(x: XGen, f: XFn, op: Int) {
  let a = x.a
  bin_load(x, f)
  movq_xr(a, 0, RAX)
  movq_xr(a, 1, RCX)
  if op == 97 || op == 98 {
    ucomisd(a, 0, 1)
    setcc(a, if_cc(op == 97, CC_E, CC_NE), RAX)
    setcc(a, if_cc(op == 97, CC_NP, CC_P), RCX)
    if op == 97 { alu_rr32(a, ALU_AND, RAX, RCX) } else { alu_rr32(a, ALU_OR, RAX, RCX) }
  } else if op == 99 {
    ucomisd(a, 1, 0)
    setcc(a, CC_A, RAX)
  } else if op == 100 {
    ucomisd(a, 0, 1)
    setcc(a, CC_A, RAX)
  } else if op == 101 {
    ucomisd(a, 1, 0)
    setcc(a, CC_AE, RAX)
  } else {
    ucomisd(a, 0, 1)
    setcc(a, CC_AE, RAX)
  }
  st(x, f, 0, RAX)
}

fn if_cc(c: Bool, yes: Int, no: Int) -> Int { return c ? yes : no }

fn arithf(x: XGen, f: XFn, sse_op: Int) {
  let a = x.a
  bin_load(x, f)
  movq_xr(a, 0, RAX)
  movq_xr(a, 1, RCX)
  sd_op(a, sse_op, 0, 1)
  movq_rx(a, RAX, 0)
  st(x, f, 0, RAX)
}

fn unf(x: XGen, f: XFn, mode: Int) {
  let a = x.a
  ld(x, f, RAX, 0)
  movq_xr(a, 0, RAX)
  if mode < 0 { sd_op(a, 81, 0, 0) } else { roundsd(a, 0, 0, mode) }
  movq_rx(a, RAX, 0)
  st(x, f, 0, RAX)
}

// rax = address in linear memory for a load/store of `size` bytes; traps when out of range
fn mem_addr(x: XGen, f: XFn, k: Int, offset: Int, size: Int) {
  let a = x.a
  load32(a, RAX, RBP, slot(f, f.d - 1 - k))
  add_ri(a, RAX, offset)
  cmp_ri(a, RAX, 65536 - size)
  trap_if(x, CC_A, XT_MEMORY)
  alu_rr(a, ALU_ADD, RAX, R15)
}

fn call_args(x: XGen, f: XFn, n: Int) {
  for i in 0..n {
    load(x.a, RAX, RBP, slot(f, f.d - n + i))
    store(x.a, RSP, 8 * i, RAX)
  }
  if n > f.max_out { f.max_out = n }
}

fn xgen_op(x: XGen, f: XFn, r: WReader, op: Int) {
  let a = x.a
  if op == 0 {
    jmp(a, x.trap_labels[XT_UNREACHABLE])
    f.alive = false
  } else if op == 1 {
    // nop
  } else if op == 12 {
    branch_to(x, f, r_uleb(r))
    f.alive = false
  } else if op == 13 {
    let depth = r_uleb(r)
    ld(x, f, RAX, 0)
    f.d -= 1
    let skip = new_label(a)
    test_rr32(a, RAX, RAX)
    jcc(a, CC_E, skip)
    branch_to(x, f, depth)
    place(a, skip)
  } else if op == 15 {
    if f.nresults > 0 { ld(x, f, RAX, 0) }
    jmp(a, f.epilogue)
    f.alive = false
  } else if op == 16 {
    let at = r.p - 1 - f.body_start
    let fi = r_uleb(r)
    let ft = x.m.types[func_type(x, fi)]
    let n = len(ft.params)
    call_args(x, f, n)
    call_l(a, x.fn_labels[fi])
    match imap_get(f.calls, at) {
      some(loc) {
        // the return address of this call, for the call path of a trap
        push(x.call_ret, a_pos(a))
        push(x.call_loc, loc)
      }
      none { }
    }
    f.d -= n
    if len(ft.results) > 0 {
      push_d(f)
      st(x, f, 0, RAX)
    }
  } else if op == 20 {
    let t = r_uleb(r)
    let ft = x.m.types[t]
    let n = len(ft.params)
    ld(x, f, R11, 0)
    f.d -= 1
    null_check(x, R11)
    call_args(x, f, n)
    load(a, R11, RBP, slot(f, f.d))
    call_r(a, R11)
    f.d -= n
    if len(ft.results) > 0 {
      push_d(f)
      st(x, f, 0, RAX)
    }
  } else if op == 26 {
    f.d -= 1
  } else if op == 27 {
    // select: [a, b, cond] -> cond ? a : b
    ld(x, f, RCX, 0)
    ld(x, f, RAX, 2)
    ld(x, f, RDX, 1)
    test_rr32(a, RCX, RCX)
    cmov(a, CC_E, RAX, RDX)
    f.d -= 2
    st(x, f, 0, RAX)
  } else if op == 35 {
    let i = r_uleb(r)
    if i < 2 { load(a, RAX, R15, TCB_G0 + 8 * i) } else { x_load_d(x, RAX, SECT_BSS, x.g_globals + 8 * i) }
    push_d(f)
    st(x, f, 0, RAX)
  } else if op == 36 {
    let i = r_uleb(r)
    ld(x, f, RAX, 0)
    f.d -= 1
    if i < 2 { store(a, R15, TCB_G0 + 8 * i, RAX) } else { x_store_d(x, SECT_BSS, x.g_globals + 8 * i, RAX) }
  } else if op >= 40 && op <= 53 {
    // loads
    let _ = r_uleb(r)
    let offset = r_uleb(r)
    var size = 8
    if op == 40 || op == 52 || op == 53 { size = 4 }
    if op == 44 || op == 45 || op == 48 || op == 49 { size = 1 }
    if op == 46 || op == 47 || op == 50 || op == 51 { size = 2 }
    mem_addr(x, f, 0, offset, size)
    if op == 40 { load32(a, RAX, RAX, 0) }
    else if op == 41 { load(a, RAX, RAX, 0) }
    else if op == 44 { load8s(a, RAX, RAX, 0); mov32(a, RAX, RAX) }
    else if op == 45 || op == 49 { load8(a, RAX, RAX, 0) }
    else if op == 46 { load16s(a, RAX, RAX, 0); mov32(a, RAX, RAX) }
    else if op == 47 || op == 51 { load16(a, RAX, RAX, 0) }
    else if op == 48 { load8s(a, RAX, RAX, 0) }
    else if op == 50 { load16s(a, RAX, RAX, 0) }
    else if op == 52 { load32s(a, RAX, RAX, 0) }
    else if op == 53 { load32(a, RAX, RAX, 0) }
    else { unsupported(x, op) }
    st(x, f, 0, RAX)
  } else if op >= 54 && op <= 62 {
    // stores
    let _ = r_uleb(r)
    let offset = r_uleb(r)
    var size = 8
    if op == 54 || op == 62 { size = 4 }
    if op == 58 || op == 60 { size = 1 }
    if op == 59 || op == 61 { size = 2 }
    mem_addr(x, f, 1, offset, size)
    ld(x, f, RCX, 0)
    f.d -= 2
    if size == 8 { store(a, RAX, 0, RCX) }
    else if size == 4 { store32(a, RAX, 0, RCX) }
    else if size == 2 { store16(a, RAX, 0, RCX) }
    else { store8(a, RAX, 0, RCX) }
  } else if op == 65 {
    let v = r_sleb(r) & 4294967295
    push_d(f)
    if v <= 2147483647 { store_i(a, RBP, slot(f, f.d - 1), v) } else {
      mov_ri(a, RAX, v)
      st(x, f, 0, RAX)
    }
  } else if op == 66 {
    let v = r_sleb(r)
    push_d(f)
    if fits32(v) { store_i(a, RBP, slot(f, f.d - 1), v) } else {
      mov_ri(a, RAX, v)
      st(x, f, 0, RAX)
    }
  } else if op == 68 {
    var v = 0
    for k in 0..8 { v = v | (r.b[r.p + k] << (8 * k)) }
    r.p += 8
    push_d(f)
    mov_ri(a, RAX, v)
    st(x, f, 0, RAX)
  } else if op == 69 {
    ld(x, f, RAX, 0)
    test_rr32(a, RAX, RAX)
    setcc(a, CC_E, RAX)
    st(x, f, 0, RAX)
  } else if op >= 70 && op <= 79 {
    let ccs = [CC_E, CC_NE, CC_L, CC_B, CC_G, CC_A, CC_LE, CC_BE, CC_GE, CC_AE]
    cmp32(x, f, ccs[op - 70])
  } else if op == 80 {
    ld(x, f, RAX, 0)
    test_rr(a, RAX, RAX)
    setcc(a, CC_E, RAX)
    st(x, f, 0, RAX)
  } else if op >= 81 && op <= 90 {
    let ccs = [CC_E, CC_NE, CC_L, CC_B, CC_G, CC_A, CC_LE, CC_BE, CC_GE, CC_AE]
    cmp64(x, f, ccs[op - 81])
  } else if op >= 97 && op <= 102 {
    cmpf(x, f, op)
  } else if op >= 106 && op <= 120 {
    xgen_i32(x, f, op)
  } else if op >= 124 && op <= 138 {
    xgen_i64(x, f, op)
  } else if op == 153 || op == 154 {
    // f64.abs / f64.neg on the bits
    ld(x, f, RAX, 0)
    if op == 153 {
      mov_ri(a, RCX, 9223372036854775807)
      alu_rr(a, ALU_AND, RAX, RCX)
    } else {
      mov_ri(a, RCX, -9223372036854775807 - 1)
      alu_rr(a, ALU_XOR, RAX, RCX)
    }
    st(x, f, 0, RAX)
  } else if op == 155 {
    unf(x, f, 2)
  } else if op == 156 {
    unf(x, f, 1)
  } else if op == 157 {
    unf(x, f, 3)
  } else if op == 158 {
    unf(x, f, 0)
  } else if op == 159 {
    unf(x, f, -1)
  } else if op == 160 {
    arithf(x, f, 88)
  } else if op == 161 {
    arithf(x, f, 92)
  } else if op == 162 {
    arithf(x, f, 89)
  } else if op == 163 {
    arithf(x, f, 94)
  } else if op == 166 {
    // copysign: magnitude of the first, sign of the second
    bin_load(x, f)
    mov_ri(a, RDX, 9223372036854775807)
    alu_rr(a, ALU_AND, RAX, RDX)
    not_r(a, RDX)
    alu_rr(a, ALU_AND, RCX, RDX)
    alu_rr(a, ALU_OR, RAX, RCX)
    st(x, f, 0, RAX)
  } else if op == 167 || op == 173 {
    ld(x, f, RAX, 0)
    mov32(a, RAX, RAX)
    st(x, f, 0, RAX)
  } else if op == 172 {
    ld(x, f, RAX, 0)
    movsxd(a, RAX, RAX)
    st(x, f, 0, RAX)
  } else if op == 176 {
    // i64.trunc_f64_s: traps on NaN and out of range
    ld(x, f, RAX, 0)
    movq_xr(a, 0, RAX)
    cvttsd2si(a, RAX, 0)
    let ok_l = new_label(a)
    mov_ri(a, RCX, -9223372036854775807 - 1)
    cmp_rr(a, RAX, RCX)
    jcc(a, CC_NE, ok_l)
    // the result is the smallest Int: valid only if the input was exactly -2^63
    mov_ri(a, RDX, -4332462841530417152)
    movq_xr(a, 1, RDX)
    ucomisd(a, 0, 1)
    trap_if(x, CC_NE, XT_CONVERT)
    trap_if(x, CC_P, XT_CONVERT)
    place(a, ok_l)
    st(x, f, 0, RAX)
  } else if op == 185 {
    ld(x, f, RAX, 0)
    cvtsi2sd(a, 0, RAX)
    movq_rx(a, RAX, 0)
    st(x, f, 0, RAX)
  } else if op == 189 || op == 191 {
    // reinterpretations: the bits stay as they are
  } else if op == 208 {
    r_heaptype(r)
    push_d(f)
    store_i(a, RBP, slot(f, f.d - 1), 0)
  } else if op == 209 {
    ld(x, f, RAX, 0)
    test_rr(a, RAX, RAX)
    setcc(a, CC_E, RAX)
    st(x, f, 0, RAX)
  } else if op == 210 {
    let fi = r_uleb(r)
    lea_label(a, RAX, x.fn_labels[fi])
    push_d(f)
    st(x, f, 0, RAX)
  } else if op == 212 {
    ld(x, f, RAX, 0)
    null_check(x, RAX)
  } else if op == 251 {
    xgen_gc(x, f, r, r_uleb(r))
  } else {
    unsupported(x, op)
  }
}

fn unsupported(x: XGen, op: Int) {
  panic("native back end: unsupported WebAssembly instruction " + Str(op))
}

fn func_type(x: XGen, fi: Int) -> Int {
  if fi < len(x.m.imports) { return x.m.import_types[fi] }
  return x.m.func_types[fi - len(x.m.imports)]
}

fn xgen_i32(x: XGen, f: XFn, op: Int) {
  let a = x.a
  bin_load(x, f)
  if op == 106 { alu_rr32(a, ALU_ADD, RAX, RCX) }
  else if op == 107 { alu_rr32(a, ALU_SUB, RAX, RCX) }
  else if op == 108 { imul_rr32(a, RAX, RCX) }
  else if op == 113 { alu_rr32(a, ALU_AND, RAX, RCX) }
  else if op == 114 { alu_rr32(a, ALU_OR, RAX, RCX) }
  else if op == 115 { alu_rr32(a, ALU_XOR, RAX, RCX) }
  else if op == 116 { shift_cl(a, 4, RAX, false) }
  else if op == 117 { shift_cl(a, 7, RAX, false) }
  else if op == 118 { shift_cl(a, 5, RAX, false) }
  else if op == 119 { shift_cl(a, 0, RAX, false) }
  else if op == 120 { shift_cl(a, 1, RAX, false) }
  else if op == 109 || op == 111 {
    // div_s / rem_s
    test_rr32(a, RCX, RCX)
    trap_if(x, CC_E, XT_DIVZERO)
    let normal = new_label(a)
    let done = new_label(a)
    cmp_ri(a, RCX, -1)
    alu_ri(a, ALU_CMP, RCX, 4294967295)
    // rcx holds the zero-extended i32: -1 is 0xFFFFFFFF
    jcc(a, CC_NE, normal)
    if op == 109 {
      alu_ri(a, ALU_CMP, RAX, 2147483648)
      trap_if(x, CC_E, XT_OVERFLOW)
      neg(a, RAX)
      mov32(a, RAX, RAX)
    } else {
      mov_ri(a, RAX, 0)
    }
    jmp(a, done)
    place(a, normal)
    cdq(a)
    idiv32(a, RCX)
    if op == 111 { mov32(a, RAX, RDX) }
    place(a, done)
  } else if op == 110 || op == 112 {
    test_rr32(a, RCX, RCX)
    trap_if(x, CC_E, XT_DIVZERO)
    mov_ri(a, RDX, 0)
    div32(a, RCX)
    if op == 112 { mov32(a, RAX, RDX) }
  } else {
    unsupported(x, op)
  }
  st(x, f, 0, RAX)
}

fn xgen_i64(x: XGen, f: XFn, op: Int) {
  let a = x.a
  bin_load(x, f)
  if op == 124 { alu_rr(a, ALU_ADD, RAX, RCX) }
  else if op == 125 { alu_rr(a, ALU_SUB, RAX, RCX) }
  else if op == 126 { imul_rr(a, RAX, RCX) }
  else if op == 131 { alu_rr(a, ALU_AND, RAX, RCX) }
  else if op == 132 { alu_rr(a, ALU_OR, RAX, RCX) }
  else if op == 133 { alu_rr(a, ALU_XOR, RAX, RCX) }
  else if op == 134 { shift_cl(a, 4, RAX, true) }
  else if op == 135 { shift_cl(a, 7, RAX, true) }
  else if op == 136 { shift_cl(a, 5, RAX, true) }
  else if op == 137 { shift_cl(a, 0, RAX, true) }
  else if op == 138 { shift_cl(a, 1, RAX, true) }
  else if op == 127 || op == 129 {
    test_rr(a, RCX, RCX)
    trap_if(x, CC_E, XT_DIVZERO)
    let normal = new_label(a)
    let done = new_label(a)
    cmp_ri(a, RCX, -1)
    jcc(a, CC_NE, normal)
    if op == 127 {
      mov_ri(a, RDX, -9223372036854775807 - 1)
      cmp_rr(a, RAX, RDX)
      trap_if(x, CC_E, XT_OVERFLOW)
      neg(a, RAX)
    } else {
      mov_ri(a, RAX, 0)
    }
    jmp(a, done)
    place(a, normal)
    cqo(a)
    idiv(a, RCX)
    if op == 129 { mov_rr(a, RAX, RDX) }
    place(a, done)
  } else if op == 128 || op == 130 {
    test_rr(a, RCX, RCX)
    trap_if(x, CC_E, XT_DIVZERO)
    mov_ri(a, RDX, 0)
    div_r(a, RCX)
    if op == 130 { mov_rr(a, RAX, RDX) }
  } else {
    unsupported(x, op)
  }
  st(x, f, 0, RAX)
}

// ---- GC instructions -------------------------------------------------------------

// rax = a new zeroed object of `size` bytes (in rcx) with type t; may collect garbage
fn x_alloc(x: XGen, t: Int) {
  mov_ri(x.a, RDX, t)
  call_l(x.a, x.rt_alloc)
}

// rcx = 16 + n * esize for the length in rax (an i32), trapping on an absurd length
fn array_bytes(x: XGen, esize: Int) {
  let a = x.a
  mov32(a, RAX, RAX)
  cmp_ri(a, RAX, 2147483647)
  trap_if(x, CC_A, XT_MEMORY)
  mov_rr(a, RCX, RAX)
  if esize == 2 { alu_rr(a, ALU_ADD, RCX, RCX) }
  if esize == 8 { shift_i(a, 4, RCX, 3, true) }
  add_ri(a, RCX, 16)
}

fn xgen_gc(x: XGen, f: XFn, r: WReader, sub: Int) {
  let a = x.a
  if sub == 0 {
    // struct.new t
    let t = r_uleb(r)
    let n = len(x.m.types[t].fields)
    mov_ri(a, RCX, 8 + 8 * n)
    x_alloc(x, t)
    for i in 0..n {
      load(a, RCX, RBP, slot(f, f.d - n + i))
      store(a, RAX, 8 + 8 * i, RCX)
    }
    f.d -= n
    push_d(f)
    st(x, f, 0, RAX)
  } else if sub == 1 {
    let t = r_uleb(r)
    mov_ri(a, RCX, 8 + 8 * len(x.m.types[t].fields))
    x_alloc(x, t)
    push_d(f)
    st(x, f, 0, RAX)
  } else if sub == 2 || sub == 3 || sub == 4 {
    let _ = r_uleb(r)
    let fld = r_uleb(r)
    ld(x, f, RAX, 0)
    null_check(x, RAX)
    load(a, RAX, RAX, 8 + 8 * fld)
    st(x, f, 0, RAX)
  } else if sub == 5 {
    let _ = r_uleb(r)
    let fld = r_uleb(r)
    ld(x, f, RAX, 1)
    ld(x, f, RCX, 0)
    f.d -= 2
    null_check(x, RAX)
    store(a, RAX, 8 + 8 * fld, RCX)
  } else if sub == 6 || sub == 7 {
    // array.new t [init, len] / array.new_default t [len]
    let t = r_uleb(r)
    let es = elem_size(x, t)
    ld(x, f, RAX, 0)
    array_bytes(x, es)
    x_alloc(x, t)
    ld(x, f, RCX, 0)
    mov32(a, RCX, RCX)
    store(a, RAX, 8, RCX)
    f.d -= 1
    if sub == 6 {
      // fill with the initial value
      ld(x, f, RDX, 0)
      let loop_l = new_label(a)
      let done = new_label(a)
      lea(a, R11, RAX, 16)
      place(a, loop_l)
      test_rr(a, RCX, RCX)
      jcc(a, CC_E, done)
      if es == 1 { store8(a, R11, 0, RDX) } else if es == 2 { store16(a, R11, 0, RDX) } else { store(a, R11, 0, RDX) }
      add_ri(a, R11, es)
      sub_ri(a, RCX, 1)
      jmp(a, loop_l)
      place(a, done)
      st(x, f, 0, RAX)
    } else {
      push_d(f)
      st(x, f, 0, RAX)
    }
  } else if sub == 8 {
    let t = r_uleb(r)
    let n = r_uleb(r)
    let es = elem_size(x, t)
    mov_ri(a, RCX, 16 + n * es)
    x_alloc(x, t)
    mov_ri(a, RCX, n)
    store(a, RAX, 8, RCX)
    for i in 0..n {
      load(a, RCX, RBP, slot(f, f.d - n + i))
      if es == 1 { store8(a, RAX, 16 + i, RCX) } else if es == 2 { store16(a, RAX, 16 + 2 * i, RCX) } else { store(a, RAX, 16 + 8 * i, RCX) }
    }
    f.d -= n
    push_d(f)
    st(x, f, 0, RAX)
  } else if sub == 9 {
    // array.new_data t seg [offset, n]: elements copied from the data segment
    let t = r_uleb(r)
    let _ = r_uleb(r)
    let es = elem_size(x, t)
    ld(x, f, RAX, 0)
    array_bytes(x, es)
    // bounds: offset + bytes - 16 <= data length
    ld(x, f, RDX, 1)
    mov32(a, RDX, RDX)
    lea(a, R11, RCX, -16)
    alu_rr(a, ALU_ADD, R11, RDX)
    cmp_ri(a, R11, len(x.m.data))
    trap_if(x, CC_A, XT_MEMORY)
    x_alloc(x, t)
    ld(x, f, RCX, 0)
    mov32(a, RCX, RCX)
    store(a, RAX, 8, RCX)
    if es == 2 { alu_rr(a, ALU_ADD, RCX, RCX) }
    if es == 8 { shift_i(a, 4, RCX, 3, true) }
    ld(x, f, RDX, 1)
    mov32(a, RDX, RDX)
    x_lea_d(x, RSI, SECT_DATA, x.g_segment)
    alu_rr(a, ALU_ADD, RSI, RDX)
    lea(a, RDI, RAX, 16)
    rep_movsb(a)
    f.d -= 1
    st(x, f, 0, RAX)
  } else if sub == 11 || sub == 12 || sub == 13 {
    // array.get[_s|_u] t [ref, i]
    let t = r_uleb(r)
    let es = elem_size(x, t)
    ld(x, f, RAX, 1)
    ld(x, f, RCX, 0)
    f.d -= 1
    null_check(x, RAX)
    mov32(a, RCX, RCX)
    alu_rm(a, ALU_CMP, RCX, RAX, 8)
    trap_if(x, CC_AE, XT_BOUNDS)
    if es == 1 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      if sub == 12 { load8s(a, RAX, RAX, 16); mov32(a, RAX, RAX) } else { load8(a, RAX, RAX, 16) }
    } else if es == 2 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      alu_rr(a, ALU_ADD, RAX, RCX)
      if sub == 12 { load16s(a, RAX, RAX, 16); mov32(a, RAX, RAX) } else { load16(a, RAX, RAX, 16) }
    } else {
      shift_i(a, 4, RCX, 3, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      load(a, RAX, RAX, 16)
    }
    st(x, f, 0, RAX)
  } else if sub == 14 {
    // array.set t [ref, i, v]
    let t = r_uleb(r)
    let es = elem_size(x, t)
    ld(x, f, RAX, 2)
    ld(x, f, RCX, 1)
    ld(x, f, RDX, 0)
    f.d -= 3
    null_check(x, RAX)
    mov32(a, RCX, RCX)
    alu_rm(a, ALU_CMP, RCX, RAX, 8)
    trap_if(x, CC_AE, XT_BOUNDS)
    if es == 1 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      store8(a, RAX, 16, RDX)
    } else if es == 2 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      alu_rr(a, ALU_ADD, RAX, RCX)
      store16(a, RAX, 16, RDX)
    } else {
      shift_i(a, 4, RCX, 3, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      store(a, RAX, 16, RDX)
    }
  } else if sub == 15 {
    ld(x, f, RAX, 0)
    null_check(x, RAX)
    load(a, RAX, RAX, 8)
    st(x, f, 0, RAX)
  } else if sub == 17 {
    // array.copy dt st [dst, di, src, si, n]
    let dt = r_uleb(r)
    let _ = r_uleb(r)
    let es = elem_size(x, dt)
    ld(x, f, RDI, 4)
    ld(x, f, RSI, 2)
    null_check(x, RDI)
    null_check(x, RSI)
    ld(x, f, RCX, 0)
    mov32(a, RCX, RCX)
    // di + n <= len(dst), si + n <= len(src)
    load32(a, RAX, RBP, slot(f, f.d - 4))
    alu_rr(a, ALU_ADD, RAX, RCX)
    alu_rm(a, ALU_CMP, RAX, RDI, 8)
    trap_if(x, CC_A, XT_BOUNDS)
    load32(a, RAX, RBP, slot(f, f.d - 2))
    alu_rr(a, ALU_ADD, RAX, RCX)
    alu_rm(a, ALU_CMP, RAX, RSI, 8)
    trap_if(x, CC_A, XT_BOUNDS)
    // byte addresses
    load32(a, RAX, RBP, slot(f, f.d - 4))
    load32(a, RDX, RBP, slot(f, f.d - 2))
    if es == 2 {
      alu_rr(a, ALU_ADD, RAX, RAX)
      alu_rr(a, ALU_ADD, RDX, RDX)
      alu_rr(a, ALU_ADD, RCX, RCX)
    } else if es == 8 {
      shift_i(a, 4, RAX, 3, true)
      shift_i(a, 4, RDX, 3, true)
      shift_i(a, 4, RCX, 3, true)
    }
    lea(a, RDI, RDI, 16)
    alu_rr(a, ALU_ADD, RDI, RAX)
    lea(a, RSI, RSI, 16)
    alu_rr(a, ALU_ADD, RSI, RDX)
    call_l(a, x.rt_memmove)
    f.d -= 5
  } else if sub == 22 || sub == 23 {
    // ref.cast (ref null? t)
    let ht = r_sleb(r)
    ld(x, f, RAX, 0)
    let done = new_label(a)
    if sub == 22 { null_check(x, RAX) } else {
      test_rr(a, RAX, RAX)
      jcc(a, CC_E, done)
    }
    if ht >= 0 {
      load32(a, RCX, RAX, 0)
      mov_ri(a, RDX, ht)
      call_l(a, x.rt_subtype)
      trap_if(x, CC_NE, XT_CAST)
    }
    place(a, done)
  } else {
    unsupported(x, 25600 + sub)
  }
}

// ---- the whole program -------------------------------------------------------------

struct XGen {
  m: WModule,
  os: Int,
  a: Asm,
  data: [Int],
  bss: Int,
  dfix: [DFix],
  fn_labels: [Int],
  trap_labels: [Int],
  imports: [ImportLib],
  import_slots: Map<Int>,
  files: [Str],
  // runtime routines
  rt_alloc: Int,
  rt_is_obj: Int,
  rt_commit: Int,
  rt_memmove: Int,
  rt_subtype: Int,
  // data and zeroed data
  g_globals: Int,
  g_mem: Int,
  g_segment: Int,
  g_supers: Int,
  g_stack_limit: Int,
  g_tcb: Int,             // the main thread's context block
  g_state: Int,           // a zeroed region for lib/native.ink's tables (__state_addr)
  code_start: Int,        // a label at the start of the code
  crash_l: Int,           // the crash handler's way into the trap code (RDI = the system's context)
  fn_starts: [Int],       // where each translated function starts (for --map)
  g_got: Int,             // Linux, programs with FFI: dlopen and dlsym, filled by the dynamic loader
  call_ret: [Int],        // return addresses (code offsets) of calls between functions of the program
  call_loc: [Int],        //   and their locations; printed as the call path of a trap (--trace)
  dynsyms: [Str],
  needed: [Str],
  flags: Int              // returned by __native_flags(): 1 = no file sandbox
}

// lea / load / store of a data address (RIP-relative, patched when the file is laid out)
fn x_lea_d(x: XGen, r: Int, sect: Int, off: Int) {
  if x.a.arch == ARCH_A64 {
    a64_adr_d(x, a64_reg(r), sect, off)
    return
  }
  rex(x.a, true, r, 0, false)
  a_byte(x.a, 141)
  a_byte(x.a, ((r & 7) << 3) | 5)
  push(x.dfix, DFix(at: a_pos(x.a), sect: sect, off: off, kind: 0))
  a_u32(x.a, 0)
}

// AArch64: rd = the address of the data: adrp + add, patched when the file is laid out
fn a64_adr_d(x: XGen, rd: Int, sect: Int, off: Int) {
  push(x.dfix, DFix(at: a_pos(x.a), sect: sect, off: off, kind: 1))
  a_ins(x.a, 0x90000000 | rd)
  a_ins(x.a, 0x91000000 | (rd << 5) | rd)
}

fn x_load_d(x: XGen, r: Int, sect: Int, off: Int) {
  if x.a.arch == ARCH_A64 {
    a64_adr_d(x, A_X16, sect, off)
    a64_ldst(x.a, A_LDR64, 8, a64_reg(r), A_X16, 0)
    return
  }
  rex(x.a, true, r, 0, false)
  a_byte(x.a, 139)
  a_byte(x.a, ((r & 7) << 3) | 5)
  push(x.dfix, DFix(at: a_pos(x.a), sect: sect, off: off, kind: 0))
  a_u32(x.a, 0)
}

fn x_store_d(x: XGen, sect: Int, off: Int, r: Int) {
  if x.a.arch == ARCH_A64 {
    a64_adr_d(x, A_X16, sect, off)
    a64_ldst(x.a, A_STR64, 8, a64_reg(r), A_X16, 0)
    return
  }
  rex(x.a, true, r, 0, false)
  a_byte(x.a, 137)
  a_byte(x.a, ((r & 7) << 3) | 5)
  push(x.dfix, DFix(at: a_pos(x.a), sect: sect, off: off, kind: 0))
  a_u32(x.a, 0)
}

// call through an import slot (Windows)
fn x_call_import(x: XGen, name: Str) {
  match map_get(x.import_slots, name) {
    some(off) {
      a_byte(x.a, 255)
      a_byte(x.a, 21)
      push(x.dfix, DFix(at: a_pos(x.a), sect: SECT_DATA, off: off, kind: 0))
      a_u32(x.a, 0)
    }
    none { panic("native back end: no import " + name) }
  }
}

// AArch64 Windows: x16 = the address in import slot `name`
fn a64_import_addr(x: XGen, name: Str) {
  match map_get(x.import_slots, name) {
    some(off) {
      a64_adr_d(x, A_X16, SECT_DATA, off)
      a64_ldst(x.a, A_LDR64, 8, A_X16, A_X16, 0)
    }
    none { panic("native back end: no import " + name) }
  }
}

// zeroed data: returns the offset of n new bytes (aligned to 16)
fn bss_alloc(x: XGen, n: Int) -> Int {
  let off = align_up(x.bss, 16)
  x.bss = off + n
  return off
}

// initialized data: returns the offset of the bytes
fn data_add(x: XGen, bytes: [Int]) -> Int {
  while len(x.data) % 16 != 0 { push(x.data, 0) }
  let off = len(x.data)
  for b in bytes { push(x.data, b) }
  return off
}

fn data_str(x: XGen, s: Str) -> Int { return data_add(x, bytes(s)) }

// Generates the executable for a WebAssembly module made by wgen.ink.
// os: OS_LINUX or OS_WINDOWS. `files` names the source files for trap messages.
fn generate_native(wasm: [Int], os: Int, files: [Str], no_sandbox: Bool, gc_stress: Bool) -> [Int] {
  return generate_native_with(wasm, os, files, (no_sandbox ? 1 : 0) | (gc_stress ? 4 : 0))
}

// opts: 1 no file sandbox, 4 collect at every allocation, 8 print the call path of a trap
fn generate_native_with(wasm: [Int], os: Int, files: [Str], opts: Int) -> [Int] {
  let m = read_module(wasm)
  let data: [Int] = []
  let dfix: [DFix] = []
  let fn_labels: [Int] = []
  let trap_labels: [Int] = []
  // a program that uses sockets (its module has the native implementation of net_connect or net_listen)
  var sockets = false
  var ffi = false
  for k in imap_keys(m.names) {
    let n = imap_get(m.names, k) ?? ""
    if n == "__nat_net_connect" || n == "__nat_net_listen" { sockets = true }
    if n == "__nat_ffi_open" { ffi = true }
  }
  let libs = native_imports(os, sockets)
  let lay = import_layout(libs)
  let arch = (opts & 32) != 0 ? ARCH_A64 : ARCH_X64
  let x = XGen(m: m, os: os, a: asm_for(arch), data: data, bss: 0, dfix: dfix, fn_labels: fn_labels,
    trap_labels: trap_labels, imports: libs, import_slots: lay.slots, files: files,
    rt_alloc: -1, rt_is_obj: -1, rt_commit: -1, rt_memmove: -1, rt_subtype: -1, g_globals: 0, g_mem: 0, g_segment: 0, g_supers: 0, g_stack_limit: 0, g_tcb: 0, g_state: 0,
    code_start: -1, crash_l: -1, fn_starts: no_ints(), g_got: 0, call_ret: no_ints(), call_loc: no_ints(), dynsyms: no_strs(), needed: no_strs(),
    flags: opts | (os == OS_WINDOWS ? 2 : 0))
  // the import tables come first in the data (Windows)
  if os == OS_WINDOWS { for _ in 0..lay.size { push(x.data, 0) } }
  x.g_globals = bss_alloc(x, 8 * max(len(m.globals), 1))
  x.g_tcb = bss_alloc(x, TCB_SIZE)
  x.g_mem = x.g_tcb
  x.g_stack_limit = x.g_tcb + TCB_LIMIT
  x.g_state = bss_alloc(x, 1048576)
  if ffi && os == OS_LINUX {
    // a program that calls C functions is linked dynamically, for dlopen / dlsym
    x.g_got = data_add(x, [0; 16])
    x.dynsyms = ["dlopen", "dlsym"]
    x.needed = ["libc.so.6", "libdl.so.2"]
  }
  x.g_segment = data_add(x, m.data)
  // supertype of each type, for ref.cast
  let supers: [Int] = []
  for t in m.types {
    for k in 0..4 { push(supers, (t.super >> (8 * k)) & 255) }
  }
  x.g_supers = data_add(x, supers)
  let a = x.a
  let n_funcs = len(m.imports) + len(m.bodies)
  for _ in 0..n_funcs { push(x.fn_labels, new_label(a)) }
  for _ in 0..XT_COUNT { push(x.trap_labels, new_label(a)) }
  x.rt_alloc = new_label(a)
  x.rt_is_obj = new_label(a)
  x.rt_commit = new_label(a)
  x.rt_memmove = new_label(a)
  x.rt_subtype = new_label(a)
  // entry point and runtime
  x.code_start = new_label(a)
  x.crash_l = new_label(a)
  place(a, x.code_start)
  let entry = a_pos(a)
  rt_entry(x)
  rt_runtime(x)
  for i in 0..len(m.imports) { rt_import(x, i, m.imports[i]) }
  for i in len(m.imports)..n_funcs { xgen_func(x, i) }
  // the traps last: they print the call path from the table the functions filled
  rt_traps(x)
  if !a_finish(a) { panic("native back end: a label was never placed") }
  if (opts & 16) != 0 {
    // --map: the start of each translated function instead of the executable
    let lines: [Str] = []
    for k in 0..len(m.imports) { push(lines, Str(x.a.labels[x.fn_labels[k]]) + " import " + m.imports[k]) }
    push(lines, Str(x.a.labels[x.rt_alloc]) + " runtime alloc")
    for key in map_keys(x.import_slots) {
      if starts_with(key, "#pos:") { push(lines, Str(unwrap(map_get(x.import_slots, key))) + " gc " + substr(key, 5, len(key))) }
    }
    push(lines, Str(x.a.labels[x.rt_memmove]) + " runtime memmove")
    for k in 0..len(x.fn_starts) {
      let fi = len(m.imports) + k
      push(lines, Str(x.fn_starts[k]) + " " + (imap_get(m.names, fi) ?? "?"))
    }
    return bytes(join(lines, "\n") + "\n")
  }
  var img = Image(code: a.code, data: x.data, bss: x.bss, entry: entry, dfix: x.dfix, imports: libs, stack: 33554432,
    dynsyms: x.dynsyms, needed: x.needed, got: x.g_got, arch: arch)
  // (AArch64 Windows: our own stack starts 1 MiB below the system's, see rt_entry)
  if arch == ARCH_A64 { img.stack = 33554432 + 2097152 }
  if os == OS_WINDOWS { return build_pe(img) }
  return build_elf(img)
}

fn no_ves() -> [VE] {
  let v: [VE] = []
  return v
}

// ---- the operand stack while code is generated ------------------------------------------

// makes the entries match d: entries above d go, new ones below are in their slots
fn vs_sync(f: XFn) {
  while len(f.vs) > f.d { let _ = pop(f.vs) }
  while len(f.vs) < f.d { push(f.vs, VE(kind: VK_SLOT, r: 0, v: 0)) }
}

// r = the value of local i
fn load_local(x: XGen, f: XFn, r: Int, i: Int) {
  if is_xloc(f, i) { movq_rx(x.a, r, f.lreg[i] - XREG_BASE) }
  else if f.lreg[i] >= 0 { mov_rr(x.a, r, f.lreg[i]) }
  else { load(x.a, r, RBP, loc_disp(f, i)) }
}

// local i = r
fn store_local(x: XGen, f: XFn, i: Int, r: Int) {
  if is_xloc(f, i) { movq_xr(x.a, f.lreg[i] - XREG_BASE, r) }
  else if f.lreg[i] >= 0 { mov_rr(x.a, f.lreg[i], r) }
  else { store(x.a, RBP, loc_disp(f, i), r) }
}

// How often each local is read or written (the most used ones go into registers).
fn count_locals(x: XGen, body: WBody, nl: Int) -> [Int] {
  let counts = [0; nl]
  let r = WReader(b: body.code, p: body.start)
  var depth = 0
  // the weight of a use: 8 times more for each loop around it (the inner loops are what run),
  // and more inside nested blocks (the branches of a loop body)
  let kinds: [Int] = []
  var weight = 1
  while depth >= 0 {
    let op = r_byte(r)
    if op == 2 || op == 3 || op == 4 {
      let _ = blocktype(x, r)
      depth += 1
      push(kinds, op)
      if op == 3 && weight < 1 << 40 { weight = weight * 8 }
    } else if op == 11 {
      depth -= 1
      if len(kinds) > 0 {
        let k = pop(kinds)
        if k == 3 && weight > 1 { weight = weight / 8 }
      }
    } else if op == 32 || op == 33 || op == 34 {
      let i = r_uleb(r)
      counts[i] = counts[i] + weight * (1 + depth)
    } else {
      skip_op(x, r, op)
    }
  }
  return counts
}

// r = a constant, without changing the flags (no xor for 0)
fn mov_ri_nf(a: Asm, r: Int, v: Int) {
  if a.arch == ARCH_A64 {
    a64_imm(a, a64_reg(r), v)
    return
  }
  if v == 0 {
    rex(a, false, 0, r, false)
    a_byte(a, 184 + (r & 7))
    a_u32(a, 0)
  } else {
    mov_ri(a, r, v)
  }
}

// r = the value of entry e (without changing the flags)
fn mat(x: XGen, f: XFn, e: VE, idx: Int, r: Int) {
  let a = x.a
  if e.kind == VK_SLOT { load(a, r, RBP, slot(f, idx)) }
  else if e.kind == VK_REG { mov_rr(a, r, e.r) }
  else if e.kind == VK_IMM { mov_ri_nf(a, r, e.v) }
  else if e.kind == VK_LOCAL { load_local(x, f, r, e.v) }
  else if e.kind == VK_XREG { movq_rx(a, r, e.r) }
  else { setcc(a, e.v, r) }
}

// xmm register xr = the value of entry e
fn mat_x(x: XGen, f: XFn, e: VE, idx: Int, xr: Int) {
  let a = x.a
  if e.kind == VK_SLOT { movsd_load(a, xr, RBP, slot(f, idx)) }
  else if e.kind == VK_XREG { movapd(a, xr, e.r) }
  else if e.kind == VK_REG { movq_xr(a, xr, e.r) }
  else if e.kind == VK_LOCAL {
    if is_xloc(f, e.v) { movapd(a, xr, f.lreg[e.v] - XREG_BASE) }
    else if f.lreg[e.v] >= 0 { movq_xr(a, xr, f.lreg[e.v]) }
    else { movsd_load(a, xr, RBP, loc_disp(f, e.v)) }
  } else {
    mat(x, f, e, idx, R11)
    movq_xr(a, xr, R11)
  }
}

// entries held in xmm register xr go to their slots
fn spill_xreg(x: XGen, f: XFn, xr: Int) {
  for i in 0..len(f.vs) {
    if f.vs[i].kind == VK_XREG && f.vs[i].r == xr { spill_entry(x, f, i) }
  }
}

// pops the top entry into xmm register xr
fn pop_to_x(x: XGen, f: XFn, xr: Int) {
  vs_sync(f)
  let idx = f.d - 1
  let e = f.vs[idx]
  if !(e.kind == VK_XREG && e.r == xr) {
    for i in 0..idx {
      if f.vs[i].kind == VK_XREG && f.vs[i].r == xr { spill_entry(x, f, i) }
    }
  }
  mat_x(x, f, e, idx, xr)
  f.d -= 1
  let _ = pop(f.vs)
}

// puts entry idx into its slot (without changing the flags)
fn spill_entry(x: XGen, f: XFn, idx: Int) {
  let a = x.a
  let e = f.vs[idx]
  if e.kind == VK_SLOT { return }
  if e.kind == VK_REG {
    store(a, RBP, slot(f, idx), e.r)
  } else if e.kind == VK_IMM {
    if fits32(e.v) {
      store_i(a, RBP, slot(f, idx), e.v)
    } else {
      mov_ri_nf(a, R11, e.v)
      store(a, RBP, slot(f, idx), R11)
    }
  } else if e.kind == VK_LOCAL {
    load_local(x, f, R11, e.v)
    store(a, RBP, slot(f, idx), R11)
  } else if e.kind == VK_XREG {
    movsd_store(a, RBP, slot(f, idx), e.r)
  } else {
    setcc(a, e.v, R11)
    store(a, RBP, slot(f, idx), R11)
  }
  f.vs[idx] = VE(kind: VK_SLOT, r: 0, v: 0)
}

// every entry into its slot
fn flush(x: XGen, f: XFn) {
  vs_sync(f)
  for i in 0..len(f.vs) { spill_entry(x, f, i) }
}

// Before a block or an if (r at its first instruction): the entries below `height` that are a
// local the block does not change, or a constant, stay as they are (they mean the same value on
// every way through it); the others go to their slots. Returns what stays.
fn flush_keep(x: XGen, f: XFn, r: WReader, height: Int) -> [VE] {
  vs_sync(f)
  let written = [false; f.nl]
  let s = WReader(b: r.b, p: r.p)
  var depth = 0
  while depth >= 0 {
    let op = r_byte(s)
    if op == 2 || op == 3 || op == 4 {
      let _ = blocktype(x, s)
      depth += 1
    } else if op == 11 {
      depth -= 1
    } else if op == 33 || op == 34 {
      written[r_uleb(s)] = true
    } else if op == 32 {
      let _ = r_uleb(s)
    } else {
      skip_op(x, s, op)
    }
  }
  let keep: [VE] = []
  for i in 0..len(f.vs) {
    let e = f.vs[i]
    if i < height && (e.kind == VK_IMM || (e.kind == VK_LOCAL && !written[e.v])) {
      push(keep, e)
    } else {
      spill_entry(x, f, i)
      if i < height { push(keep, VE(kind: VK_SLOT, r: 0, v: 0)) }
    }
  }
  return keep
}

// At the end (or else) of a block: what stays (keep) is left alone, the rest goes to the slots.
fn flush_above(x: XGen, f: XFn, keep: [VE]) {
  vs_sync(f)
  for i in 0..len(f.vs) {
    if i >= len(keep) || keep[i].kind == VK_SLOT { spill_entry(x, f, i) }
  }
}

fn restore_keep(f: XFn, keep: [VE]) {
  for i in 0..len(keep) {
    if i < len(f.vs) { f.vs[i] = keep[i] }
  }
}

// entries held in register r go to their slots (before r is changed)
fn spill_reg(x: XGen, f: XFn, r: Int) {
  for i in 0..len(f.vs) {
    if f.vs[i].kind == VK_REG && f.vs[i].r == r { spill_entry(x, f, i) }
  }
}

// entries that stand for local i go to their slots (before local i is changed)
fn spill_local(x: XGen, f: XFn, i: Int) {
  for k in 0..len(f.vs) {
    if f.vs[k].kind == VK_LOCAL && f.vs[k].v == i { spill_entry(x, f, k) }
  }
}

fn vs_push(f: XFn, e: VE) {
  push_d(f)
  vs_sync(f)
  f.vs[f.d - 1] = e
}

// the top entry, popped
fn vs_pop(f: XFn) -> VE {
  vs_sync(f)
  let e = f.vs[f.d - 1]
  f.d -= 1
  let _ = pop(f.vs)
  return e
}

// pops the top entry into register r (other entries in r go to their slots first)
fn pop_to(x: XGen, f: XFn, r: Int) {
  vs_sync(f)
  let idx = f.d - 1
  let e = f.vs[idx]
  if !(e.kind == VK_REG && e.r == r) {
    for i in 0..idx {
      if f.vs[i].kind == VK_REG && f.vs[i].r == r { spill_entry(x, f, i) }
    }
  }
  mat(x, f, e, idx, r)
  f.d -= 1
  let _ = pop(f.vs)
}

// Instructions handled with values in registers; false for the rest (which see every
// entry in its slot).
fn xgen_simple(x: XGen, f: XFn, r: WReader, op: Int) -> Bool {
  let a = x.a
  if op == 32 {
    vs_push(f, VE(kind: VK_LOCAL, r: 0, v: r_uleb(r)))
  } else if op == 33 || op == 34 {
    let i = r_uleb(r)
    vs_sync(f)
    let e = f.vs[f.d - 1]
    if e.kind == VK_XREG {
      let _ = vs_pop(f)
      spill_local(x, f, i)
      if is_xloc(f, i) { movapd(a, f.lreg[i] - XREG_BASE, e.r) }
      else if f.lreg[i] >= 0 { movq_rx(a, f.lreg[i], e.r) }
      else { movsd_store(a, RBP, loc_disp(f, i), e.r) }
      if op == 34 { vs_push(f, e) }
      return true
    }
    if op == 33 && e.kind == VK_IMM && fits32(e.v) && f.lreg[i] < 0 {
      let _ = vs_pop(f)
      spill_local(x, f, i)
      store_i(a, RBP, loc_disp(f, i), e.v)
      return true
    }
    pop_to(x, f, RAX)
    spill_local(x, f, i)
    store_local(x, f, i, RAX)
    if op == 34 { vs_push(f, VE(kind: VK_REG, r: RAX, v: 0)) }
  } else if op == 65 {
    vs_push(f, VE(kind: VK_IMM, r: 0, v: r_sleb(r) & 4294967295))
  } else if op == 66 {
    vs_push(f, VE(kind: VK_IMM, r: 0, v: r_sleb(r)))
  } else if op == 68 {
    var v = 0
    for k in 0..8 { v = v | (r.b[r.p + k] << (8 * k)) }
    r.p += 8
    vs_push(f, VE(kind: VK_IMM, r: 0, v: v))
  } else if op == 26 {
    let _ = vs_pop(f)
  } else if op == 69 || op == 80 {
    vs_sync(f)
    let e = f.vs[f.d - 1]
    if e.kind == VK_FLAGS {
      f.vs[f.d - 1] = VE(kind: VK_FLAGS, r: 0, v: e.v ^ 1)
      return true
    }
    pop_to(x, f, RAX)
    spill_reg(x, f, RAX)
    if op == 69 { test_rr32(a, RAX, RAX) } else { test_rr(a, RAX, RAX) }
    vs_push_cond(x, f, r, CC_E)
  } else if (op >= 70 && op <= 79) || (op >= 81 && op <= 90) {
    let ccs = [CC_E, CC_NE, CC_L, CC_B, CC_G, CC_A, CC_LE, CC_BE, CC_GE, CC_AE]
    let wide = op >= 81
    let cc = ccs[op - (wide ? 81 : 70)]
    vs_sync(f)
    let b = f.vs[f.d - 1]
    if b.kind == VK_IMM && fits32(b.v) && (wide || b.v < 2147483648) {
      let _ = vs_pop(f)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      if wide { cmp_ri(a, RAX, b.v) } else if a.arch == ARCH_A64 {
        a64_imm(a, A_X17, b.v)
        a64_alu3(a, ALU_CMP, 0, 0, A_X17, false)
      } else {
        rex(a, false, 0, RAX, false)
        a_byte(a, 129)
        modrr(a, ALU_CMP, RAX)
        a_u32(a, b.v)
      }
    } else {
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      spill_reg(x, f, RCX)
      if wide { cmp_rr(a, RAX, RCX) } else { alu_rr32(a, ALU_CMP, RAX, RCX) }
    }
    vs_push_cond(x, f, r, cc)
  } else if op == 106 || op == 107 || op == 113 || op == 114 || op == 115 || op == 124 || op == 125 || op == 131 || op == 132 || op == 133 {
    let wide = op >= 124
    var alu = ALU_ADD
    let k = op - (wide ? 124 : 106)
    if k == 1 { alu = ALU_SUB }
    if k == 7 { alu = ALU_AND }
    if k == 8 { alu = ALU_OR }
    if k == 9 { alu = ALU_XOR }
    vs_sync(f)
    let b = f.vs[f.d - 1]
    if wide && b.kind == VK_IMM && fits32(b.v) {
      let _ = vs_pop(f)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      alu_ri(a, alu, RAX, b.v)
    } else {
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      if wide { alu_rr(a, alu, RAX, RCX) } else { alu_rr32(a, alu, RAX, RCX) }
    }
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if op == 108 || op == 126 {
    pop_to(x, f, RCX)
    pop_to(x, f, RAX)
    spill_reg(x, f, RAX)
    if op == 126 { imul_rr(a, RAX, RCX) } else { imul_rr32(a, RAX, RCX) }
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if (op >= 116 && op <= 120) || (op >= 134 && op <= 138) {
    let wide = op >= 134
    let digits = [4, 7, 5, 0, 1]
    let dg = digits[op - (wide ? 134 : 116)]
    vs_sync(f)
    let b = f.vs[f.d - 1]
    if b.kind == VK_IMM {
      let _ = vs_pop(f)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      shift_i(a, dg, RAX, b.v & (wide ? 63 : 31), wide)
    } else {
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      shift_cl(a, dg, RAX, wide)
    }
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if op >= 160 && op <= 163 {
    let ops = [88, 92, 89, 94]
    pop_to_x(x, f, 1)
    pop_to_x(x, f, 0)
    spill_xreg(x, f, 0)
    sd_op(a, ops[op - 160], 0, 1)
    vs_push(f, VE(kind: VK_XREG, r: 0, v: 0))
  } else if op >= 99 && op <= 102 {
    // f64 lt / gt / le / ge (NaN-safe "above" tests; lt and le swap the operands)
    pop_to_x(x, f, 1)
    pop_to_x(x, f, 0)
    if op == 99 || op == 101 { ucomisd(a, 1, 0) } else { ucomisd(a, 0, 1) }
    vs_push_cond(x, f, r, (op == 99 || op == 100) ? CC_A : CC_AE)
  } else if op >= 155 && op <= 159 {
    pop_to_x(x, f, 0)
    spill_xreg(x, f, 0)
    if op == 159 { sd_op(a, 81, 0, 0) } else {
      let modes = [2, 1, 3, 0]
      roundsd(a, 0, 0, modes[op - 155])
    }
    vs_push(f, VE(kind: VK_XREG, r: 0, v: 0))
  } else if op == 185 {
    pop_to(x, f, RAX)
    spill_xreg(x, f, 0)
    cvtsi2sd(a, 0, RAX)
    vs_push(f, VE(kind: VK_XREG, r: 0, v: 0))
  } else if op == 167 || op == 173 || op == 172 {
    pop_to(x, f, RAX)
    spill_reg(x, f, RAX)
    if op == 172 { movsxd(a, RAX, RAX) } else { mov32(a, RAX, RAX) }
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if op == 189 || op == 191 {
    // reinterpretations: nothing to do
  } else if op == 251 && r.b[r.p] < 128 && (r.b[r.p] == 2 || r.b[r.p] == 5 || r.b[r.p] == 11 || r.b[r.p] == 13 || r.b[r.p] == 14 || r.b[r.p] == 15 || r.b[r.p] == 120 || r.b[r.p] == 121) {
    // field and element access: nothing is allocated, so the values can stay in registers.
    // 120 / 121: array.get / array.set whose index the loop versioning proved in range
    // (wgen.ink), so without the null and bounds checks
    var sub = r_uleb(r)
    let unchecked = sub == 120 || sub == 121
    if sub == 120 { sub = 11 }
    if sub == 121 { sub = 14 }
    if sub == 15 {
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      null_check(x, RAX)
      load(a, RAX, RAX, 8)
      vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
      return true
    }
    let t = r_uleb(r)
    if sub == 2 {
      let fld = r_uleb(r)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      null_check(x, RAX)
      if x.m.types[t].fields[fld] == VT_F64 {
        spill_xreg(x, f, 0)
        movsd_load(a, 0, RAX, 8 + 8 * fld)
        vs_push(f, VE(kind: VK_XREG, r: 0, v: 0))
      } else {
        load(a, RAX, RAX, 8 + 8 * fld)
        vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
      }
      return true
    }
    if sub == 5 {
      let fld = r_uleb(r)
      vs_sync(f)
      if f.vs[f.d - 1].kind == VK_XREG {
        pop_to_x(x, f, 1)
        pop_to(x, f, RAX)
        spill_reg(x, f, RAX)
        null_check(x, RAX)
        movsd_store(a, RAX, 8 + 8 * fld, 1)
        return true
      }
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      null_check(x, RAX)
      store(a, RAX, 8 + 8 * fld, RCX)
      return true
    }
    let es = elem_size(x, t)
    let dbl = x.m.types[t].fields[0] == VT_F64
    vs_sync(f)
    if sub == 14 && dbl && f.vs[f.d - 1].kind == VK_XREG {
      pop_to_x(x, f, 1)
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      mov32(a, RCX, RCX)
      if !unchecked {
        null_check(x, RAX)
        alu_rm(a, ALU_CMP, RCX, RAX, 8)
        trap_if(x, CC_AE, XT_BOUNDS)
      }
      shift_i(a, 4, RCX, 3, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      movsd_store(a, RAX, 16, 1)
      return true
    }
    if sub == 14 {
      pop_to(x, f, RDX)
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      mov32(a, RCX, RCX)
      if !unchecked {
        null_check(x, RAX)
        alu_rm(a, ALU_CMP, RCX, RAX, 8)
        trap_if(x, CC_AE, XT_BOUNDS)
      }
      if es == 1 {
        alu_rr(a, ALU_ADD, RAX, RCX)
        store8(a, RAX, 16, RDX)
      } else if es == 2 {
        alu_rr(a, ALU_ADD, RAX, RCX)
        alu_rr(a, ALU_ADD, RAX, RCX)
        store16(a, RAX, 16, RDX)
      } else {
        shift_i(a, 4, RCX, 3, true)
        alu_rr(a, ALU_ADD, RAX, RCX)
        store(a, RAX, 16, RDX)
      }
      return true
    }
    // array.get / array.get_u
    pop_to(x, f, RCX)
    pop_to(x, f, RAX)
    spill_reg(x, f, RAX)
    mov32(a, RCX, RCX)
    if !unchecked {
      null_check(x, RAX)
      alu_rm(a, ALU_CMP, RCX, RAX, 8)
      trap_if(x, CC_AE, XT_BOUNDS)
    }
    if es == 1 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      load8(a, RAX, RAX, 16)
    } else if es == 2 {
      alu_rr(a, ALU_ADD, RAX, RCX)
      alu_rr(a, ALU_ADD, RAX, RCX)
      load16(a, RAX, RAX, 16)
    } else if dbl {
      shift_i(a, 4, RCX, 3, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      spill_xreg(x, f, 0)
      movsd_load(a, 0, RAX, 16)
      vs_push(f, VE(kind: VK_XREG, r: 0, v: 0))
      return true
    } else {
      shift_i(a, 4, RCX, 3, true)
      alu_rr(a, ALU_ADD, RAX, RCX)
      load(a, RAX, RAX, 16)
    }
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if op == 197 || op == 198 || op == 199 {
    // checked Int add / sub / mul (native_checked in wgen.ink): the machine's operation and
    // a jump to the trap (integer overflow at `loc`) when it overflowed
    let loc = r_uleb(r)
    vs_sync(f)
    let b = f.vs[f.d - 1]
    if op != 199 && b.kind == VK_IMM && fits32(b.v) {
      let _ = vs_pop(f)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      alu_ri(a, op == 197 ? ALU_ADD : ALU_SUB, RAX, b.v)
    } else {
      pop_to(x, f, RCX)
      pop_to(x, f, RAX)
      spill_reg(x, f, RAX)
      if op == 197 { alu_rr(a, ALU_ADD, RAX, RCX) } else if op == 198 { alu_rr(a, ALU_SUB, RAX, RCX) } else { imul_rr(a, RAX, RCX) }
    }
    let fine = new_label(a)
    jcc(a, CC_NO, fine)
    store_i(a, R15, TCB_G0, 1)
    store_i(a, R15, TCB_G0 + 8, loc)
    jmp(a, x.trap_labels[XT_UNREACHABLE])
    place(a, fine)
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  } else if op == 16 {
    // a direct call: the arguments go straight from where they are into the outgoing area;
    // what lies below them goes to its slots (the callee may change every scratch register)
    let at = r.p - 1 - f.body_start
    let fi = r_uleb(r)
    let ft = x.m.types[func_type(x, fi)]
    let n = len(ft.params)
    vs_sync(f)
    for i in 0..f.d - n { spill_entry(x, f, i) }
    for k in 0..n {
      let idx = f.d - n + k
      // (R11: no entry is ever kept there, so an argument in RAX is not lost)
      mat(x, f, f.vs[idx], idx, R11)
      store(a, RSP, 8 * k, R11)
    }
    if n > f.max_out { f.max_out = n }
    for _ in 0..n {
      f.d -= 1
      let _ = pop(f.vs)
    }
    call_l(a, x.fn_labels[fi])
    match imap_get(f.calls, at) {
      some(loc) {
        push(x.call_ret, a_pos(a))
        push(x.call_loc, loc)
      }
      none { }
    }
    if len(ft.results) > 0 { vs_push(f, VE(kind: VK_REG, r: RAX, v: 0)) }
  } else if op == 13 {
    let depth = r_uleb(r)
    vs_sync(f)
    let e = f.vs[f.d - 1]
    let skip = new_label(a)
    if e.kind == VK_FLAGS {
      let _ = vs_pop(f)
      flush(x, f)
      jcc(a, e.v ^ 1, skip)
    } else {
      pop_to(x, f, RAX)
      flush(x, f)
      test_rr32(a, RAX, RAX)
      jcc(a, CC_E, skip)
    }
    branch_to(x, f, depth)
    place(a, skip)
  } else {
    return false
  }
  return true
}

// After a comparison: the condition stays in the flags when the next instruction tests it
// (br_if, if, eqz), else it becomes 0 / 1 in RAX.
fn vs_push_cond(x: XGen, f: XFn, r: WReader, cc: Int) {
  let next = r.b[r.p]
  if next == 13 || next == 4 || next == 69 {
    vs_push(f, VE(kind: VK_FLAGS, r: 0, v: cc))
  } else {
    setcc(x.a, cc, RAX)
    vs_push(f, VE(kind: VK_REG, r: RAX, v: 0))
  }
}
