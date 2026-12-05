// Threads of the native back end: the machine-code part. Threads share no memory:
// each has its own context block (R15), heap pages and collector, and a value
// crosses from one thread to another only as a copy:
//
// - copy_out writes the objects a value reaches into one block (a "blob"): its
//   own objects are copied, references among them become indexes, and references
//   to objects of other threads (the main thread's constants) stay addresses;
// - copy_in rebuilds the objects in the receiving thread's heap.
//
// The tables of threads and channels, the queues and the waiting are written in
// Ink (lib/native.ink); this file gives them: a lock and a condition to wait on,
// starting an operating-system thread, the thread's entry, and the intrinsics
// whose arguments are references (thread_start, chan_send, chan_recv, chan_recv_any).

const TCB_START: Int = 65816           // the blob of the closure a new thread runs
const TCB_CTID: Int = 65824            // Linux: the thread id, cleared at exit; Windows: the thread handle
const TCB_GCOFF: Int = 65832           // no collection while a copy is rebuilt

struct ThrVars { lock: Int, cv: Int, seq: Int, trap: Int }

fn thr_vars(x: XGen) -> ThrVars {
  match map_get(x.import_slots, "#thr") {
    some(b) { return ThrVars(lock: b, cv: b + 8, seq: b + 16, trap: b + 24) }
    none { }
  }
  let b = bss_alloc(x, 64)
  map_set(x.import_slots, "#thr", b)
  return thr_vars(x)
}

// the function index of an Ink function of the module by name (lib/native.ink)
fn fn_by_name(x: XGen, name: Str) -> Int {
  for k in imap_keys(x.m.names) {
    if (imap_get(x.m.names, k) ?? "") == name { return k }
  }
  panic("native back end: no function " + name)
}

fn has_fn(x: XGen, name: Str) -> Bool {
  for k in imap_keys(x.m.names) {
    if (imap_get(x.m.names, k) ?? "") == name { return true }
  }
  return false
}

// ---- the lock and the condition ----------------------------------------------------------

// lock(): the runtime's one lock. unlock(). wait(RDI = ms, < 0: no limit): with the lock
// held, releases it until woken (or the time is up) and takes it again. wake(): wakes
// every waiter.
fn rt_thr_sync(x: XGen, lock_l: Int, unlock_l: Int, wait_l: Int, wake_l: Int) {
  let a = x.a
  let t = thr_vars(x)
  if x.os == OS_WINDOWS {
    place(a, lock_l)
    x_lea_d(x, RCX, SECT_BSS, t.lock)
    win_call(x, "AcquireSRWLockExclusive")
    ret(a)
    place(a, unlock_l)
    x_lea_d(x, RCX, SECT_BSS, t.lock)
    win_call(x, "ReleaseSRWLockExclusive")
    ret(a)
    place(a, wait_l)
    x_lea_d(x, RCX, SECT_BSS, t.cv)
    x_lea_d(x, RDX, SECT_BSS, t.lock)
    mov_rr(a, R8, RDI)
    test_rr(a, RDI, RDI)
    let finite = new_label(a)
    jcc(a, CC_NS, finite)
    mov_ri(a, R8, 4294967295)            // INFINITE
    place(a, finite)
    mov_ri(a, R9, 0)
    win_call(x, "SleepConditionVariableSRW")
    ret(a)
    place(a, wake_l)
    x_lea_d(x, RCX, SECT_BSS, t.cv)
    win_call(x, "WakeAllConditionVariable")
    ret(a)
    return
  }
  // Linux: a spin lock (yielding while it is taken) and a futex on a counter
  place(a, lock_l)
  let spin = new_label(a)
  let got = new_label(a)
  place(a, spin)
  mov_ri(a, RAX, 1)
  x_lea_d(x, R11, SECT_BSS, t.lock)
  xchg_m32(a, R11, 0, RAX)
  test_rr32(a, RAX, RAX)
  jcc(a, CC_E, got)
  mov_ri(a, RAX, 24)                     // sched_yield
  syscall_op(a)
  jmp(a, spin)
  place(a, got)
  ret(a)
  place(a, unlock_l)
  mov_ri(a, RAX, 0)
  x_lea_d(x, R11, SECT_BSS, t.lock)
  xchg_m32(a, R11, 0, RAX)
  ret(a)
  place(a, wait_l)
  push_r(a, RBX)
  push_r(a, R12)
  sub_ri(a, RSP, 24)
  mov_rr(a, R12, RDI)
  x_load_d(x, RBX, SECT_BSS, t.seq)
  mov32(a, RBX, RBX)
  call_l(a, unlock_l)
  // futex(&seq, FUTEX_WAIT_PRIVATE, seen, timeout)
  x_lea_d(x, RDI, SECT_BSS, t.seq)
  mov_ri(a, RSI, 128)
  mov_rr(a, RDX, RBX)
  mov_ri(a, R10, 0)
  let forever = new_label(a)
  test_rr(a, R12, R12)
  jcc(a, CC_S, forever)
  mov_rr(a, RAX, R12)
  mov_ri(a, RCX, 1000)
  mov_ri(a, RDX, 0)
  div_r(a, RCX)
  store(a, RSP, 0, RAX)
  imul_rri(a, RDX, RDX, 1000000)
  store(a, RSP, 8, RDX)
  mov_rr(a, R10, RSP)
  mov_rr(a, RDX, RBX)
  place(a, forever)
  mov_ri(a, RAX, 202)
  syscall_op(a)
  call_l(a, lock_l)
  add_ri(a, RSP, 24)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)
  place(a, wake_l)
  mov_ri(a, RAX, 1)
  x_lea_d(x, R11, SECT_BSS, t.seq)
  lock_xadd(a, R11, 0, RAX)
  x_lea_d(x, RDI, SECT_BSS, t.seq)
  mov_ri(a, RSI, 129)                    // FUTEX_WAKE_PRIVATE
  mov_ri(a, RDX, 2147483647)
  mov_ri(a, RAX, 202)
  syscall_op(a)
  ret(a)
}

// ---- blobs ---------------------------------------------------------------------------------

// blob_alloc(RCX = bytes) -> RAX; blob_free(RDI). Memory outside every thread's heap.
fn rt_blobs(x: XGen, alloc_l: Int, free_l: Int) {
  let a = x.a
  place(a, alloc_l)
  if x.os == OS_WINDOWS {
    push_r(a, RCX)
    push_r(a, RCX)
    win_call(x, "GetProcessHeap")
    pop_r(a, R8)
    pop_r(a, R8)
    mov_rr(a, RCX, RAX)
    mov_ri(a, RDX, 0)
    win_call(x, "HeapAlloc")
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, x.trap_labels[XT_OOM])
    ret(a)
    place(a, free_l)
    push_r(a, RDI)
    push_r(a, RDI)
    win_call(x, "GetProcessHeap")
    pop_r(a, R8)
    pop_r(a, R8)
    mov_rr(a, RCX, RAX)
    mov_ri(a, RDX, 0)
    win_call(x, "HeapFree")
    ret(a)
    return
  }
  // Linux: a mapping of its own; its size is kept in the 16 bytes before the block
  lea(a, RSI, RCX, 16 + 4095)
  alu_ri(a, ALU_AND, RSI, -4096)
  push_r(a, RSI)
  mov_ri(a, RDI, 0)
  mov_ri(a, RDX, 3)
  mov_ri(a, R10, 34)
  mov_ri(a, R8, -1)
  mov_ri(a, R9, 0)
  mov_ri(a, RAX, 9)
  syscall_op(a)
  pop_r(a, RSI)
  cmp_ri(a, RAX, -4096)
  jcc(a, CC_A, x.trap_labels[XT_OOM])
  store(a, RAX, 0, RSI)
  add_ri(a, RAX, 16)
  ret(a)
  place(a, free_l)
  lea(a, RDI, RDI, -16)
  load(a, RSI, RDI, 0)
  mov_ri(a, RAX, 11)
  syscall_op(a)
  ret(a)
}

// ---- copies --------------------------------------------------------------------------------

// Emits a loop over the reference fields of the object in RBX; the body gets the
// address of each field in R10 and may change RAX, RCX, RDX, RSI, RDI, R8, R9, R11.
fn ref_loop(x: XGen, types_off: Int, body: fn()) {
  let a = x.a
  let done = new_label(a)
  let arr = new_label(a)
  push_r(a, R12)
  push_r(a, R13)
  load32(a, RAX, RBX, 0)
  cmp_ri(a, RAX, len(x.m.types))
  jcc(a, CC_AE, done)
  x_lea_d(x, R11, SECT_DATA, types_off)
  shift_i(a, 4, RAX, 4, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load32(a, RCX, R11, 0)
  cmp_ri(a, RCX, 2)
  jcc(a, CC_E, arr)
  test_rr(a, RCX, RCX)
  jcc(a, CC_NE, done)
  load32(a, R12, R11, 4)
  x_lea_d(x, RAX, SECT_DATA, 0)
  alu_rr(a, ALU_ADD, R12, RAX)
  load32(a, R13, R12, 0)
  let fl = new_label(a)
  place(a, fl)
  test_rr(a, R13, R13)
  jcc(a, CC_E, done)
  add_ri(a, R12, 4)
  load32(a, R10, R12, 0)
  alu_rr(a, ALU_ADD, R10, RBX)
  body()
  sub_ri(a, R13, 1)
  jmp(a, fl)
  place(a, arr)
  load(a, R13, RBX, 8)
  lea(a, R12, RBX, 16)
  let el = new_label(a)
  place(a, el)
  test_rr(a, R13, R13)
  jcc(a, CC_E, done)
  mov_rr(a, R10, R12)
  body()
  add_ri(a, R12, 8)
  sub_ri(a, R13, 1)
  jmp(a, el)
  place(a, done)
  pop_r(a, R13)
  pop_r(a, R12)
}

// RAX = the size in bytes (a multiple of 8) of the object in RBX (uses RCX, RDX, R11)
fn obj_size(x: XGen, types_off: Int) {
  let a = x.a
  let arr = new_label(a)
  let done = new_label(a)
  load32(a, RAX, RBX, 0)
  x_lea_d(x, R11, SECT_DATA, types_off)
  shift_i(a, 4, RAX, 4, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load32(a, RCX, R11, 0)
  test_rr(a, RCX, RCX)
  jcc(a, CC_NE, arr)
  load32(a, RAX, R11, 8)                 // fields
  shift_i(a, 4, RAX, 3, true)
  add_ri(a, RAX, 8)
  jmp(a, done)
  place(a, arr)
  load32(a, RCX, R11, 12)                // element size
  load(a, RAX, RBX, 8)
  imul_rr(a, RAX, RCX)
  add_ri(a, RAX, 16 + 7)
  alu_ri(a, ALU_AND, RAX, -8)
  place(a, done)
}

// copy_out(RDI = object) -> RAX = blob. Blob: next (8), unused (8), count (8), bytes (8),
// then the objects one after another. Visited objects carry index + 1 in header bits 33 and up.
fn rt_copy_out(x: XGen, l: Int, types_off: Int, is_obj: Int, alloc_l: Int, free_l: Int) {
  let a = x.a
  place(a, l)
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  push_r(a, R14)
  sub_ri(a, RSP, 40)
  // [rsp]: list, [rsp+8]: capacity, [rsp+16]: count, [rsp+24]: total bytes, [rsp+32]: blob
  push_r(a, RDI)
  mov_ri(a, RCX, 8 * 4096)
  call_l(a, alloc_l)
  pop_r(a, RDI)
  store(a, RSP, 0, RAX)
  store_i(a, RSP, 8, 4096)
  store(a, RAX, 0, RDI)
  store_i(a, RSP, 16, 1)
  mov_rr(a, RBX, RDI)
  obj_size(x, types_off)
  store(a, RSP, 24, RAX)
  mov_ri(a, RCX, 1)
  shift_i(a, 4, RCX, 33, true)
  load(a, RAX, RBX, 0)
  alu_rr(a, ALU_OR, RAX, RCX)
  store(a, RBX, 0, RAX)
  // breadth first: each object's references join the list once
  mov_ri(a, R14, 0)
  let walk = new_label(a)
  let walked = new_label(a)
  place(a, walk)
  load(a, RAX, RSP, 16)
  cmp_rr(a, R14, RAX)
  jcc(a, CC_AE, walked)
  load(a, RAX, RSP, 0)
  mov_rr(a, RCX, R14)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RAX, RCX)
  load(a, RBX, RAX, 0)
  ref_loop(x, types_off, fn() {
    let skip = new_label(a)
    load(a, RDI, R10, 0)
    test_rr(a, RDI, RDI)
    jcc(a, CC_E, skip)
    push_r(a, R10)
    push_r(a, RDI)
    call_l(a, is_obj)
    pop_r(a, RDI)
    pop_r(a, R10)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, skip)
    load(a, RAX, RDI, 0)
    shift_i(a, 5, RAX, 33, true)
    test_rr(a, RAX, RAX)
    jcc(a, CC_NE, skip)
    // new: index = count; grow the list if full
    load(a, RAX, RSP, 16 + 16)
    load(a, RCX, RSP, 8 + 16)
    let room = new_label(a)
    cmp_rr(a, RAX, RCX)
    jcc(a, CC_B, room)
    push_r(a, RDI)
    push_r(a, R10)
    load(a, RCX, RSP, 8 + 32)
    shift_i(a, 4, RCX, 4, true)
    call_l(a, alloc_l)
    load(a, RSI, RSP, 0 + 32)
    load(a, RCX, RSP, 16 + 32)
    shift_i(a, 4, RCX, 3, true)
    mov_rr(a, RDI, RAX)
    push_r(a, RAX)
    rep_movsb(a)
    load(a, RDI, RSP, 0 + 40)
    call_l(a, free_l)
    pop_r(a, RAX)
    store(a, RSP, 0 + 32, RAX)
    load(a, RCX, RSP, 8 + 32)
    alu_rr(a, ALU_ADD, RCX, RCX)
    store(a, RSP, 8 + 32, RCX)
    pop_r(a, R10)
    pop_r(a, RDI)
    load(a, RAX, RSP, 16 + 16)
    place(a, room)
    load(a, RCX, RSP, 0 + 16)
    mov_rr(a, RDX, RAX)
    shift_i(a, 4, RDX, 3, true)
    alu_rr(a, ALU_ADD, RCX, RDX)
    store(a, RCX, 0, RDI)
    lea(a, RCX, RAX, 1)
    store(a, RSP, 16 + 16, RCX)
    shift_i(a, 4, RCX, 33, true)
    load(a, RDX, RDI, 0)
    alu_rr(a, ALU_OR, RDX, RCX)
    store(a, RDI, 0, RDX)
    push_r(a, RBX)
    mov_rr(a, RBX, RDI)
    obj_size(x, types_off)
    pop_r(a, RBX)
    alu_rm(a, ALU_ADD, RAX, RSP, 24 + 16)
    store(a, RSP, 24 + 16, RAX)
    place(a, skip)
  })
  add_ri(a, R14, 1)
  jmp(a, walk)
  place(a, walked)
  // the blob
  load(a, RCX, RSP, 24)
  add_ri(a, RCX, 32)
  call_l(a, alloc_l)
  store(a, RSP, 32, RAX)
  store_i(a, RAX, 0, 0)
  load(a, RCX, RSP, 16)
  store(a, RAX, 16, RCX)
  load(a, RCX, RSP, 24)
  store(a, RAX, 24, RCX)
  lea(a, R12, RAX, 32)                   // where the next object goes
  mov_ri(a, R14, 0)
  let cp = new_label(a)
  let cpd = new_label(a)
  place(a, cp)
  load(a, RAX, RSP, 16)
  cmp_rr(a, R14, RAX)
  jcc(a, CC_AE, cpd)
  load(a, RAX, RSP, 0)
  mov_rr(a, RCX, R14)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RAX, RCX)
  load(a, RBX, RAX, 0)
  obj_size(x, types_off)
  mov_rr(a, RCX, RAX)
  mov_rr(a, RSI, RBX)
  mov_rr(a, RDI, R12)
  push_r(a, RCX)
  rep_movsb(a)
  // the copy's references: indexes or addresses; its header without the index
  push_r(a, RBX)
  mov_rr(a, RBX, R12)
  load(a, RAX, RBX, 0)
  mov_ri(a, RCX, 4294967295)
  alu_rr(a, ALU_AND, RAX, RCX)
  store(a, RBX, 0, RAX)
  ref_loop(x, types_off, fn() {
    let zero = new_label(a)
    let shared = new_label(a)
    let next_l = new_label(a)
    load(a, RDI, R10, 0)
    test_rr(a, RDI, RDI)
    jcc(a, CC_E, zero)
    push_r(a, R10)
    push_r(a, RDI)
    call_l(a, is_obj)
    pop_r(a, RDI)
    pop_r(a, R10)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, shared)
    load(a, RAX, RDI, 0)
    shift_i(a, 5, RAX, 33, true)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, shared)
    alu_rr(a, ALU_ADD, RAX, RAX)         // (index + 1) * 2
    store(a, R10, 0, RAX)
    jmp(a, next_l)
    place(a, shared)
    alu_rr(a, ALU_ADD, RDI, RDI)
    alu_ri(a, ALU_OR, RDI, 1)            // address * 2 + 1
    store(a, R10, 0, RDI)
    place(a, zero)
    place(a, next_l)
  })
  pop_r(a, RBX)
  pop_r(a, RCX)
  alu_rr(a, ALU_ADD, R12, RCX)
  add_ri(a, R14, 1)
  jmp(a, cp)
  place(a, cpd)
  // clear the indexes in the originals
  mov_ri(a, R14, 0)
  let cl = new_label(a)
  let cld = new_label(a)
  place(a, cl)
  load(a, RAX, RSP, 16)
  cmp_rr(a, R14, RAX)
  jcc(a, CC_AE, cld)
  load(a, RAX, RSP, 0)
  mov_rr(a, RCX, R14)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RAX, RCX)
  load(a, RBX, RAX, 0)
  load(a, RAX, RBX, 0)
  mov_ri(a, RCX, 8589934591)             // type and mark bit
  alu_rr(a, ALU_AND, RAX, RCX)
  store(a, RBX, 0, RAX)
  add_ri(a, R14, 1)
  jmp(a, cl)
  place(a, cld)
  load(a, RDI, RSP, 0)
  call_l(a, free_l)
  load(a, RAX, RSP, 32)
  add_ri(a, RSP, 40)
  pop_r(a, R14)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)
}

// copy_in(RDI = blob) -> RAX = the first object, rebuilt in this thread's heap (no collection meanwhile)
fn rt_copy_in(x: XGen, l: Int, types_off: Int, alloc_l: Int, free_l: Int) {
  let a = x.a
  place(a, l)
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  push_r(a, R14)
  sub_ri(a, RSP, 24)
  // [rsp]: blob, [rsp+8]: addresses, [rsp+16]: count
  store(a, RSP, 0, RDI)
  load(a, RCX, RDI, 16)
  store(a, RSP, 16, RCX)
  shift_i(a, 4, RCX, 3, true)
  add_ri(a, RCX, 8)
  call_l(a, alloc_l)
  store(a, RSP, 8, RAX)
  store_i(a, R15, TCB_GCOFF, 1)
  load(a, R12, RSP, 0)
  add_ri(a, R12, 32)                     // the next object of the blob
  mov_ri(a, R14, 0)
  let mk = new_label(a)
  let mkd = new_label(a)
  place(a, mk)
  load(a, RAX, RSP, 16)
  cmp_rr(a, R14, RAX)
  jcc(a, CC_AE, mkd)
  mov_rr(a, RBX, R12)
  obj_size(x, types_off)
  mov_rr(a, R13, RAX)
  mov_rr(a, RCX, RAX)
  load32(a, RDX, RBX, 0)
  call_l(a, x.rt_alloc)
  mov_rr(a, RDI, RAX)
  mov_rr(a, RSI, R12)
  mov_rr(a, RCX, R13)
  push_r(a, RAX)
  rep_movsb(a)
  pop_r(a, RAX)
  load(a, RCX, RSP, 8)
  mov_rr(a, RDX, R14)
  shift_i(a, 4, RDX, 3, true)
  alu_rr(a, ALU_ADD, RCX, RDX)
  store(a, RCX, 0, RAX)
  alu_rr(a, ALU_ADD, R12, R13)
  add_ri(a, R14, 1)
  jmp(a, mk)
  place(a, mkd)
  // references: an index becomes the new object's address, an address stays
  mov_ri(a, R14, 0)
  let fx = new_label(a)
  let fxd = new_label(a)
  place(a, fx)
  load(a, RAX, RSP, 16)
  cmp_rr(a, R14, RAX)
  jcc(a, CC_AE, fxd)
  load(a, RAX, RSP, 8)
  mov_rr(a, RCX, R14)
  shift_i(a, 4, RCX, 3, true)
  alu_rr(a, ALU_ADD, RAX, RCX)
  load(a, RBX, RAX, 0)
  ref_loop(x, types_off, fn() {
    let zero = new_label(a)
    let addr = new_label(a)
    load(a, RAX, R10, 0)
    test_rr(a, RAX, RAX)
    jcc(a, CC_E, zero)
    mov_rr(a, RCX, RAX)
    shift_i(a, 5, RCX, 1, true)
    test_rr(a, RAX, RAX)
    test_al1(a)
    jcc(a, CC_NE, addr)
    sub_ri(a, RCX, 1)
    shift_i(a, 4, RCX, 3, true)
    load(a, RDX, RSP, 8 + 16)
    alu_rr(a, ALU_ADD, RDX, RCX)
    load(a, RCX, RDX, 0)
    place(a, addr)
    store(a, R10, 0, RCX)
    place(a, zero)
  })
  add_ri(a, R14, 1)
  jmp(a, fx)
  place(a, fxd)
  store_i(a, R15, TCB_GCOFF, 0)
  load(a, RAX, RSP, 8)
  load(a, RBX, RAX, 0)
  mov_rr(a, RDI, RAX)
  call_l(a, free_l)
  mov_rr(a, RAX, RBX)
  add_ri(a, RSP, 24)
  pop_r(a, R14)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)
}

// ---- threads ------------------------------------------------------------------------------

struct ThrLabels { lock: Int, unlock: Int, wait: Int, wake: Int, alloc: Int, free: Int, copy_out: Int, copy_in: Int,
  body: Int, win_start: Int }

fn thr_labels(x: XGen) -> ThrLabels {
  match map_get(x.import_slots, "#thrl") {
    some(b) {
      return ThrLabels(lock: b, unlock: b + 1, wait: b + 2, wake: b + 3, alloc: b + 4, free: b + 5, copy_out: b + 6,
        copy_in: b + 7, body: b + 8, win_start: b + 9)
    }
    none { }
  }
  let b = new_label(x.a)
  for _ in 1..10 { let _ = new_label(x.a) }
  map_set(x.import_slots, "#thrl", b)
  return thr_labels(x)
}

// calls the Ink function `name` with arguments already stored at [rsp] .. by the caller
fn call_ink(x: XGen, name: Str) { call_l(x.a, x.fn_labels[fn_by_name(x, name)]) }

// Emits the routines (only for programs that use threads).
fn rt_thr(x: XGen, types_off: Int) {
  let a = x.a
  let l = thr_labels(x)
  rt_thr_sync(x, l.lock, l.unlock, l.wait, l.wake)
  rt_blobs(x, l.alloc, l.free)
  rt_copy_out(x, l.copy_out, types_off, x.rt_is_obj, l.alloc, l.free)
  rt_copy_in(x, l.copy_in, types_off, l.alloc, l.free)
  // Windows: a new thread starts here with its context block in RCX
  place(a, l.win_start)
  if a.arch == ARCH_A64 {
    a64_mov(a, 1, 0)                                                         // the argument (x0)
    a_ins(a, 0xD1400000 | (16 << 10) | (31 << 5) | 28)                       // x28 = sp - 64 KiB
  }
  mov_rr(a, R15, RCX)
  store(a, R15, TCB_TOP, RSP)
  mov_rr(a, RAX, RSP)
  mov_ri(a, RCX, 2097152 - 262144)
  alu_rr(a, ALU_SUB, RAX, RCX)
  store(a, R15, TCB_LIMIT, RAX)
  // every new thread: its closure rebuilt from the blob, run, then the end
  place(a, l.body)
  load(a, RDI, R15, TCB_START)
  call_l(a, l.copy_in)
  push_r(a, RAX)
  push_r(a, RAX)
  load(a, RDI, R15, TCB_START)
  call_l(a, l.free)
  load(a, RAX, RSP, 0)
  load(a, R11, RAX, 8)                   // the closure's code
  sub_ri(a, RSP, 16)
  store(a, RSP, 0, RAX)
  call_r(a, R11)
  load(a, RAX, R15, TCB_SLOT)
  store(a, RSP, 0, RAX)
  call_ink(x, "__natx_thread_end")
  if x.os == OS_WINDOWS {
    mov_ri(a, RCX, 0)
    win_call(x, "ExitThread")
  } else {
    mov_ri(a, RDI, 0)
    mov_ri(a, RAX, 60)                   // exit: this thread only
    syscall_op(a)
  }
  ud2(a)
}

// the host functions (imports) of threads; called like translated functions
fn rt_thr_import(x: XGen, name: Str) -> Bool {
  let a = x.a
  let l = thr_labels(x)
  if name == "ink_lock" {
    call_l(a, l.lock)
  } else if name == "ink_unlock" {
    call_l(a, l.unlock)
  } else if name == "ink_wait" {
    load(a, RDI, RBP, 16)
    call_l(a, l.wait)
  } else if name == "ink_wake" {
    call_l(a, l.wake)
  } else if name == "ink_blob_free" {
    load(a, RDI, RBP, 16)
    call_l(a, l.free)
  } else if name == "ink_release_pages" {
    load(a, RDI, RBP, 16)
    rt_release_pages(x)
  } else if name == "ink_spawn" {
    // (context block) -> 0, or < 0 if the system refuses
    load(a, R12, RBP, 16)
    if x.os == OS_WINDOWS {
      mov_ri(a, RCX, 0)
      mov_ri(a, RDX, 2097152)
      lea_label(a, R8, l.win_start)
      mov_rr(a, R9, R12)
      mov_ri(a, R10, 0)                  // the whole stack committed (frames may be larger than a page)
      mov_ri(a, R11, 0)
      win_call6(x, "CreateThread")
      store(a, R12, TCB_CTID, RAX)
      let made = new_label(a)
      test_rr(a, RAX, RAX)
      jcc(a, CC_NE, made)
      mov_ri(a, RAX, -1)
      let out = new_label(a)
      jmp(a, out)
      place(a, made)
      mov_ri(a, RAX, 0)
      place(a, out)
    } else {
      // clone(VM | FS | FILES | SIGHAND | THREAD | SYSVSEM | CHILD_SETTID | CHILD_CLEARTID, stack, 0, &ctid, 0)
      mov_ri(a, RDI, 19205888)
      load(a, RSI, R12, TCB_TOP)
      mov_ri(a, RDX, 0)
      lea(a, R10, R12, TCB_CTID)
      mov_ri(a, R8, 0)
      mov_ri(a, RAX, 56)
      syscall_op(a)
      let parent = new_label(a)
      test_rr(a, RAX, RAX)
      jcc(a, CC_NE, parent)
      mov_rr(a, R15, R12)
      jmp(a, l.body)
      place(a, parent)
      let ok_l = new_label(a)
      jcc(a, CC_NS, ok_l)
      mov_ri(a, RAX, -1)
      place(a, ok_l)
      let done = new_label(a)
      test_rr(a, RAX, RAX)
      jcc(a, CC_S, done)
      mov_ri(a, RAX, 0)
      place(a, done)
    }
  } else if name == "ink_thread_start" {
    load(a, RDI, RBP, 16)
    call_l(a, l.copy_out)
    sub_ri(a, RSP, 16)
    store(a, RSP, 0, RAX)
    call_ink(x, "__natx_thread_start")
    add_ri(a, RSP, 16)
  } else if name == "ink_chan_send" {
    load(a, RDI, RBP, 24)
    call_l(a, l.copy_out)
    sub_ri(a, RSP, 16)
    store(a, RSP, 8, RAX)
    load(a, RAX, RBP, 16)
    store(a, RSP, 0, RAX)
    call_ink(x, "__natx_chan_send")
    add_ri(a, RSP, 16)
  } else if name == "ink_chan_recv" || name == "ink_chan_recv_any" {
    let any = name == "ink_chan_recv_any"
    let n = any ? 3 : 2
    sub_ri(a, RSP, 32)
    for k in 0..n {
      load(a, RAX, RBP, 16 + 8 * k)
      store(a, RSP, 8 * k, RAX)
    }
    call_ink(x, any ? "__natx_chan_recv_any" : "__natx_chan_recv")
    add_ri(a, RSP, 32)
    let none_l = new_label(a)
    let out = new_label(a)
    test_rr(a, RAX, RAX)
    jcc(a, CC_LE, none_l)
    // a blob: its copy goes into slot 0 of the holder
    mov_rr(a, RDI, RAX)
    call_l(a, l.copy_in)
    load(a, RCX, RBP, 16 + 8 * n)
    store(a, RCX, 8, RAX)
    if any { load(a, RAX, R15, 36904) } else { mov_ri(a, RAX, 0) }
    jmp(a, out)
    place(a, none_l)
    if !any {
      // -1: closed or unknown -> 1; -2: time is up -> 2
      neg(a, RAX)
    }
    place(a, out)
  } else {
    return false
  }
  return true
}

// the pages of thread RDI become unused (it has ended; nothing refers to its objects)
fn rt_release_pages(x: XGen) {
  let a = x.a
  let g = gc_vars(x)
  push_r(a, RDI)
  gc_lock(x, g.lock)
  pop_r(a, RDI)
  mov_ri(a, RCX, 0)
  let loop_l = new_label(a)
  let next_l = new_label(a)
  let done = new_label(a)
  place(a, loop_l)
  x_load_d(x, RAX, SECT_BSS, g.next_page)
  cmp_rr(a, RCX, RAX)
  jcc(a, CC_AE, done)
  x_lea_d(x, R11, SECT_BSS, g.owners)
  alu_rr(a, ALU_ADD, R11, RCX)
  load8(a, RAX, R11, 0)
  cmp_rr(a, RAX, RDI)
  jcc(a, CC_NE, next_l)
  x_lea_d(x, R11, SECT_BSS, g.pages)
  alu_rr(a, ALU_ADD, R11, RCX)
  mov_ri(a, RAX, 0)
  store8(a, R11, 0, RAX)
  place(a, next_l)
  add_ri(a, RCX, 1)
  jmp(a, loop_l)
  place(a, done)
  gc_unlock(x, g.lock)
}
