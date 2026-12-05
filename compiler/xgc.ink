// The garbage collector of the native back end, as machine code: a non-moving
// mark-sweep collector over 64 KiB pages in the reserved heap.
//
// - Small objects (up to 2048 bytes) live in pages of one size class each and are
//   handed out from a free list per class; large objects take whole pages.
// - The page table (one byte per page) says what a page holds: 0 unused, 1..24 a
//   size class, 254 the first page of a large object, 253 one of its other pages.
// - Roots: every word of the machine stack (translated code keeps all values in
//   frame slots, so a reference is either there or in a global), the WebAssembly
//   globals and the runtime's own variables. A word counts only if it is the start
//   of a live object (conservative for the stack). The heap is traced precisely:
//   a type table says which fields of each struct type, and whether the elements
//   of each array type, are references.
// - A collection starts when the bytes allocated since the last one exceed a
//   limit: twice what was alive after it, at least 8 MiB.

const GC_PAGE: Int = 65536
const GC_PAGES: Int = 1048576           // 64 GiB of address space / 64 KiB
const GC_CLASSES: Int = 24
const GC_FREE: Int = 4294967295         // header of a free small object (type -1)
const GC_MARK: Int = 4294967296         // the mark bit in a header (bit 32)
const GC_STACK: Int = 1048576           // entries of the mark stack
const GC_MIN_LIMIT: Int = 8388608

fn gc_class_sizes() -> [Int] {
  return [16, 32, 48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 640, 768, 896, 1024,
    1280, 1536, 1792, 2048]
}

// zeroed data of the collector
struct GcVars {
  pages: Int,             // page table, GC_PAGES bytes
  owners: Int,            // the thread that each page belongs to, GC_PAGES bytes
  lock: Int,              // taken while pages are claimed
  free: Int,              // free list head per class (8 bytes each)
  next_page: Int,         // the next page never used
  since: Int,             // bytes allocated since the last collection
  limit: Int,             // collect when `since` exceeds this
  live: Int,              // bytes alive after the last collection
  stack_top: Int,         // where the machine stack starts (its highest address)
  mstack: Int,            // the mark stack
  overflow: Int,          // the mark stack overflowed
  peak: Int
}

fn gc_vars(x: XGen) -> GcVars {
  match map_get(x.import_slots, "#gc") {
    some(b) {
      return GcVars(pages: b, owners: b + GC_PAGES + 8 * GC_CLASSES + 64 + 8 * GC_STACK,
        lock: b + GC_PAGES + 8 * GC_CLASSES + 56, free: b + GC_PAGES, next_page: b + GC_PAGES + 8 * GC_CLASSES,
        since: b + GC_PAGES + 8 * GC_CLASSES + 8, limit: b + GC_PAGES + 8 * GC_CLASSES + 16,
        live: b + GC_PAGES + 8 * GC_CLASSES + 24, stack_top: b + GC_PAGES + 8 * GC_CLASSES + 32,
        mstack: b + GC_PAGES + 8 * GC_CLASSES + 64, overflow: b + GC_PAGES + 8 * GC_CLASSES + 40,
        peak: b + GC_PAGES + 8 * GC_CLASSES + 48)
    }
    none { }
  }
  let b = bss_alloc(x, GC_PAGES + 8 * GC_CLASSES + 64 + 8 * GC_STACK + GC_PAGES)
  map_set(x.import_slots, "#gc", b)
  return gc_vars(x)
}

// The type table: for each type, 8 bytes: kind (0 struct, 1 array of numbers, 2 array
// of references, 3 other) and, for a struct, the offset in the data of its list of
// reference field offsets (u32 count, then u32 byte offsets).
fn gc_type_table(x: XGen) -> Int {
  let tbl: [Int] = []
  let lists: [Int] = []
  // the lists go first so that their offsets are known
  let list_off: [Int] = []
  for t in x.m.types {
    if t.kind == WT_STRUCT {
      let refs: [Int] = []
      for i in 0..len(t.fields) {
        if t.fields[i] == VT_REF { push(refs, 8 + 8 * i) }
      }
      let bytes_: [Int] = []
      for k in 0..4 { push(bytes_, (len(refs) >> (8 * k)) & 255) }
      for r in refs {
        for k in 0..4 { push(bytes_, (r >> (8 * k)) & 255) }
      }
      push(list_off, data_add(x, bytes_))
    } else {
      push(list_off, 0)
    }
  }
  for i in 0..len(x.m.types) {
    let t = x.m.types[i]
    var kind = 3
    var nf = 0
    var es = 8
    if t.kind == WT_STRUCT {
      kind = 0
      nf = len(t.fields)
    }
    if t.kind == WT_ARRAY {
      kind = t.fields[0] == VT_REF ? 2 : 1
      if t.fields[0] == VT_I8 { es = 1 }
      if t.fields[0] == VT_I16 { es = 2 }
    }
    for v in [kind, list_off[i], nf, es] {
      for k in 0..4 { push(tbl, (v >> (8 * k)) & 255) }
    }
  }
  let off = data_add(x, tbl)
  map_set(x.import_slots, "#types", off)
  return off
}

// Emits rt_alloc and the collector.
fn rt_gc(x: XGen) {
  let a = x.a
  let v = rt_vars(x)
  let g = gc_vars(x)
  let sizes = gc_class_sizes()
  // size (in 16-byte units, 1..128) -> class
  let cls: [Int] = [0]
  for u in 1..129 {
    var c = 0
    while sizes[c] < 16 * u { c += 1 }
    push(cls, c)
  }
  let cls_off = data_add(x, cls)
  let sz: [Int] = []
  for s in sizes {
    for k in 0..4 { push(sz, (s >> (8 * k)) & 255) }
  }
  let sz_off = data_add(x, sz)
  let types_off = gc_type_table(x)
  let collect = new_label(a)
  let new_page = new_label(a)
  let mark_word = new_label(a)

  // ---- alloc(RCX = bytes, RDX = type) -> RAX: zeroed, header set ----
  place(a, x.rt_alloc)
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  mov_rr(a, R12, RCX)
  mov_rr(a, R13, RDX)
  add_ri(a, R12, 15)
  alu_ri(a, ALU_AND, R12, -16)
  // a collection when enough was allocated since the last (or always, under stress)
  let no_gc = new_label(a)
  load(a, RAX, R15, TCB_SINCE)
  alu_rr(a, ALU_ADD, RAX, R12)
  store(a, R15, TCB_SINCE, RAX)
  alu_mi(a, ALU_CMP, R15, TCB_GCOFF, 0)
  jcc(a, CC_NE, no_gc)
  if (x.flags & 4) == 0 {
    alu_rm(a, ALU_CMP, RAX, R15, TCB_GCLIMIT)
    jcc(a, CC_BE, no_gc)
  }
  call_l(a, collect)
  place(a, no_gc)
  cmp_ri(a, R12, 2048)
  let large = new_label(a)
  jcc(a, CC_A, large)
  // small: class from the size
  mov_rr(a, RAX, R12)
  shift_i(a, 5, RAX, 4, true)
  x_lea_d(x, R11, SECT_DATA, cls_off)
  alu_rr(a, ALU_ADD, R11, RAX)
  load8(a, RBX, R11, 0)                 // class
  let have = new_label(a)
  let again = new_label(a)
  place(a, again)
  lea(a, R11, R15, TCB_FREE)
  mov_rr(a, RAX, RBX)
  shift_i(a, 4, RAX, 3, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load(a, RAX, R11, 0)
  test_rr(a, RAX, RAX)
  jcc(a, CC_NE, have)
  // no free object: a new page for the class, carved into free objects
  mov_rr(a, RDI, RBX)
  add_ri(a, RDI, 1)
  mov_ri(a, RSI, 1)
  call_l(a, new_page)                   // RAX = page address
  x_lea_d(x, R11, SECT_DATA, sz_off)
  mov_rr(a, RCX, RBX)
  shift_i(a, 4, RCX, 2, true)
  alu_rr(a, ALU_ADD, R11, RCX)
  load32(a, RCX, R11, 0)                // class size
  // objects at multiples of the class size (what mark_word accepts), from the last
  // one that fits down to the first, each pushed on the list
  mov_rr(a, R10, RAX)
  mov_ri(a, RAX, GC_PAGE)
  mov_ri(a, RDX, 0)
  div_r(a, RCX)                         // objects per page
  sub_ri(a, RAX, 1)
  imul_rr(a, RAX, RCX)
  lea(a, RDX, R10, 0)
  alu_rr(a, ALU_ADD, RDX, RAX)          // the last object
  mov_rr(a, RAX, R10)
  lea(a, R11, R15, TCB_FREE)
  mov_rr(a, R8, RBX)
  shift_i(a, 4, R8, 3, true)
  alu_rr(a, ALU_ADD, R11, R8)
  mov_ri(a, R9, GC_FREE)
  let carve = new_label(a)
  let carved = new_label(a)
  place(a, carve)
  cmp_rr(a, RDX, RAX)
  jcc(a, CC_B, carved)
  store(a, RDX, 0, R9)
  load(a, R10, R11, 0)
  store(a, RDX, 8, R10)
  store(a, R11, 0, RDX)
  alu_rr(a, ALU_SUB, RDX, RCX)
  jmp(a, carve)
  place(a, carved)
  jmp(a, again)
  place(a, have)
  // unlink, zero, set the header
  load(a, RCX, RAX, 8)
  store(a, R11, 0, RCX)
  mov_rr(a, RDI, RAX)
  mov_rr(a, RBX, RAX)
  mov_rr(a, RCX, R12)
  mov_ri(a, RAX, 0)
  rep_stosb(a)
  mov_rr(a, RAX, RBX)
  mov32(a, R13, R13)
  store(a, RAX, 0, R13)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)
  // large: whole pages (fresh pages are zero; reused ones are zeroed)
  place(a, large)
  mov_rr(a, RSI, R12)
  mov_ri(a, RAX, GC_PAGE - 1)
  alu_rr(a, ALU_ADD, RSI, RAX)
  shift_i(a, 5, RSI, 16, true)          // pages
  mov_ri(a, RDI, 254)
  call_l(a, new_page)
  mov_rr(a, RBX, RAX)
  mov_rr(a, RDI, RAX)
  mov_rr(a, RCX, R12)
  mov_ri(a, RAX, 0)
  rep_stosb(a)
  mov_rr(a, RAX, RBX)
  mov32(a, R13, R13)
  store(a, RAX, 0, R13)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)

  // ---- new_page(RDI = kind, RSI = pages) -> RAX: pages marked with the kind ----
  // reuses a run of unused pages below next_page, else takes new ones
  place(a, new_page)
  map_set(x.import_slots, "#pos:new_page", a_pos(a))
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  mov_rr(a, R12, RDI)
  mov_rr(a, R13, RSI)
  gc_lock(x, g.lock)
  x_lea_d(x, R11, SECT_BSS, g.pages)
  x_load_d(x, R8, SECT_BSS, g.next_page)
  // first fit over the pages used so far
  mov_ri(a, RBX, 0)                     // candidate start
  mov_ri(a, RCX, 0)                     // run length
  mov_ri(a, RDX, 0)                     // index
  let scan = new_label(a)
  let fresh = new_label(a)
  let found = new_label(a)
  let used_l = new_label(a)
  place(a, scan)
  cmp_rr(a, RDX, R8)
  jcc(a, CC_AE, fresh)
  lea(a, RAX, R11, 0)
  alu_rr(a, ALU_ADD, RAX, RDX)
  load8(a, RAX, RAX, 0)
  test_rr(a, RAX, RAX)
  jcc(a, CC_NE, used_l)
  test_rr(a, RCX, RCX)
  let cont = new_label(a)
  jcc(a, CC_NE, cont)
  mov_rr(a, RBX, RDX)
  place(a, cont)
  add_ri(a, RCX, 1)
  add_ri(a, RDX, 1)
  cmp_rr(a, RCX, R13)
  jcc(a, CC_AE, found)
  jmp(a, scan)
  place(a, used_l)
  mov_ri(a, RCX, 0)
  add_ri(a, RDX, 1)
  jmp(a, scan)
  place(a, fresh)
  // pages at next_page (continuing a free run that reaches it)
  test_rr(a, RCX, RCX)
  let start_new = new_label(a)
  jcc(a, CC_NE, start_new)
  mov_rr(a, RBX, R8)
  place(a, start_new)
  lea(a, RAX, RBX, 0)
  alu_rr(a, ALU_ADD, RAX, R13)          // end page
  mov_ri(a, RCX, GC_PAGES)
  cmp_rr(a, RAX, RCX)
  jcc(a, CC_A, x.trap_labels[XT_OOM])
  x_store_d(x, SECT_BSS, g.next_page, RAX)
  // make sure the memory is usable (Windows commits as it goes)
  shift_i(a, 4, RAX, 16, true)
  x_load_d(x, RCX, SECT_BSS, v.heap_base)
  alu_rr(a, ALU_ADD, RAX, RCX)
  mov_rr(a, RDI, RAX)
  call_l(a, x.rt_commit)
  place(a, found)
  // the pages belong to this thread: the owner first, then the kind. Other threads read
  // both without the lock (kind first): a page they see in use already has its new
  // owner, so its previous owner can never take it for one of its own
  x_lea_d(x, R8, SECT_BSS, g.owners)
  alu_rr(a, ALU_ADD, R8, RBX)
  load(a, RDX, R15, TCB_SLOT)
  mov_ri(a, RCX, 0)
  let ow = new_label(a)
  let owd = new_label(a)
  place(a, ow)
  cmp_rr(a, RCX, R13)
  jcc(a, CC_AE, owd)
  store8(a, R8, 0, RDX)
  add_ri(a, R8, 1)
  add_ri(a, RCX, 1)
  jmp(a, ow)
  place(a, owd)
  mem_fence(a)
  // mark the pages: the kind on the first, 253 on the rest of a large object
  x_lea_d(x, R11, SECT_BSS, g.pages)
  lea(a, RAX, R11, 0)
  alu_rr(a, ALU_ADD, RAX, RBX)
  store8(a, RAX, 0, R12)
  mov_ri(a, RCX, 1)
  let mk = new_label(a)
  let mkd = new_label(a)
  place(a, mk)
  cmp_rr(a, RCX, R13)
  jcc(a, CC_AE, mkd)
  mov_ri(a, RDX, 253)
  lea(a, R8, RAX, 0)
  alu_rr(a, ALU_ADD, R8, RCX)
  store8(a, R8, 0, RDX)
  add_ri(a, RCX, 1)
  jmp(a, mk)
  place(a, mkd)
  gc_unlock(x, g.lock)
  mov_rr(a, RAX, RBX)
  shift_i(a, 4, RAX, 16, true)
  x_load_d(x, RCX, SECT_BSS, v.heap_base)
  alu_rr(a, ALU_ADD, RAX, RCX)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)

  // ---- is_obj(RDI) -> RAX: 1 if RDI is the start of a live object of this thread ----
  place(a, x.rt_is_obj)
  let io_no = new_label(a)
  let io_large = new_label(a)
  let io_ok = new_label(a)
  x_load_d(x, RAX, SECT_BSS, v.heap_base)
  mov_rr(a, RCX, RDI)
  alu_rr(a, ALU_SUB, RCX, RAX)
  jcc(a, CC_B, io_no)
  mov_rr(a, RDX, RCX)
  shift_i(a, 5, RDX, 16, true)
  x_load_d(x, R8, SECT_BSS, g.next_page)
  cmp_rr(a, RDX, R8)
  jcc(a, CC_AE, io_no)
  x_lea_d(x, R11, SECT_BSS, g.pages)
  alu_rr(a, ALU_ADD, R11, RDX)
  load8(a, R8, R11, 0)
  test_rr(a, R8, R8)
  jcc(a, CC_E, io_no)
  // the owner after the kind (new_page writes them the other way round)
  mem_fence(a)
  x_lea_d(x, R11, SECT_BSS, g.owners)
  alu_rr(a, ALU_ADD, R11, RDX)
  load8(a, R11, R11, 0)
  alu_rm(a, ALU_CMP, R11, R15, TCB_SLOT)
  jcc(a, CC_NE, io_no)
  cmp_ri(a, R8, 254)
  jcc(a, CC_E, io_large)
  cmp_ri(a, R8, GC_CLASSES)
  jcc(a, CC_A, io_no)
  x_lea_d(x, R11, SECT_DATA, sz_off)
  lea(a, R9, R8, -1)
  shift_i(a, 4, R9, 2, true)
  alu_rr(a, ALU_ADD, R11, R9)
  load32(a, R9, R11, 0)
  mov_rr(a, RAX, RCX)
  alu_ri(a, ALU_AND, RAX, GC_PAGE - 1)
  mov_ri(a, RDX, 0)
  div_r(a, R9)
  test_rr(a, RDX, RDX)
  jcc(a, CC_NE, io_no)
  jmp(a, io_ok)
  place(a, io_large)
  alu_ri(a, ALU_AND, RCX, GC_PAGE - 1)
  jcc(a, CC_NE, io_no)
  place(a, io_ok)
  load(a, RAX, RDI, 0)
  mov_ri(a, RCX, GC_FREE)
  cmp_rr(a, RAX, RCX)
  jcc(a, CC_E, io_no)
  mov_ri(a, RAX, 1)
  ret(a)
  place(a, io_no)
  mov_ri(a, RAX, 0)
  ret(a)

  // ---- mark_word(RDI = a word that may be a reference) ----
  // if it is the start of an object not yet marked: mark it and push it
  place(a, mark_word)
  map_set(x.import_slots, "#pos:mark_word", a_pos(a))
  let mw_done = new_label(a)
  x_load_d(x, RAX, SECT_BSS, v.heap_base)
  mov_rr(a, RCX, RDI)
  alu_rr(a, ALU_SUB, RCX, RAX)
  jcc(a, CC_B, mw_done)
  mov_rr(a, RDX, RCX)
  shift_i(a, 5, RDX, 16, true)          // page index
  x_load_d(x, R8, SECT_BSS, g.next_page)
  cmp_rr(a, RDX, R8)
  jcc(a, CC_AE, mw_done)
  x_lea_d(x, R11, SECT_BSS, g.pages)
  alu_rr(a, ALU_ADD, R11, RDX)
  load8(a, R8, R11, 0)                  // kind
  test_rr(a, R8, R8)
  jcc(a, CC_E, mw_done)
  // the owner after the kind (new_page writes them the other way round)
  mem_fence(a)
  x_lea_d(x, R11, SECT_BSS, g.owners)
  alu_rr(a, ALU_ADD, R11, RDX)
  load8(a, R11, R11, 0)
  alu_rm(a, ALU_CMP, R11, R15, TCB_SLOT)
  jcc(a, CC_NE, mw_done)
  let mw_large = new_label(a)
  let mw_ok = new_label(a)
  cmp_ri(a, R8, 254)
  jcc(a, CC_E, mw_large)
  cmp_ri(a, R8, GC_CLASSES)
  jcc(a, CC_A, mw_done)
  // small: the offset in the page must be a multiple of the class size
  x_lea_d(x, R11, SECT_DATA, sz_off)
  lea(a, R9, R8, -1)
  shift_i(a, 4, R9, 2, true)
  alu_rr(a, ALU_ADD, R11, R9)
  load32(a, R9, R11, 0)
  mov_rr(a, RAX, RCX)
  alu_ri(a, ALU_AND, RAX, GC_PAGE - 1)
  mov_ri(a, RDX, 0)
  div_r(a, R9)
  test_rr(a, RDX, RDX)
  jcc(a, CC_NE, mw_done)
  jmp(a, mw_ok)
  place(a, mw_large)
  alu_ri(a, ALU_AND, RCX, GC_PAGE - 1)
  jcc(a, CC_NE, mw_done)
  place(a, mw_ok)
  // a free object is not a reference; an object already marked is done
  load(a, RAX, RDI, 0)
  mov_ri(a, RCX, GC_FREE)
  cmp_rr(a, RAX, RCX)
  jcc(a, CC_E, mw_done)
  mov_ri(a, RCX, GC_MARK)
  test_rr(a, RAX, RCX)
  jcc(a, CC_NE, mw_done)
  alu_rr(a, ALU_OR, RAX, RCX)
  store(a, RDI, 0, RAX)
  // push (R14 = mark stack top; its end in the context block)
  let mw_full = new_label(a)
  alu_rm(a, ALU_CMP, R14, R15, TCB_MEND)
  jcc(a, CC_AE, mw_full)
  store(a, R14, 0, RDI)
  add_ri(a, R14, 8)
  ret(a)
  place(a, mw_full)
  store_i(a, R15, TCB_OVER, 1)
  place(a, mw_done)
  ret(a)

  // ---- collect: mark from the roots, trace, sweep ----
  place(a, collect)
  map_set(x.import_slots, "#pos:collect", a_pos(a))
  push_r(a, RBX)
  push_r(a, R12)
  push_r(a, R13)
  push_r(a, R14)
  // the registers that may hold local variables are roots too: on the stack, scanned with it
  if a.arch == ARCH_A64 { for r in [A_L24, A_L25, A_L26, A_L27] { push_r(a, r) } }
  load(a, R14, R15, TCB_MSTACK)
  store_i(a, R15, TCB_OVER, 0)
  // roots: the stack, from here to its top
  mov_rr(a, RBX, RSP)
  load(a, R12, R15, TCB_TOP)
  let sl = new_label(a)
  let sd = new_label(a)
  place(a, sl)
  cmp_rr(a, RBX, R12)
  jcc(a, CC_AE, sd)
  load(a, RDI, RBX, 0)
  call_l(a, mark_word)
  add_ri(a, RBX, 8)
  jmp(a, sl)
  place(a, sd)
  // the globals and the runtime's variables
  for i in 0..max(len(x.m.globals), 1) {
    x_load_d(x, RDI, SECT_BSS, x.g_globals + 8 * i)
    call_l(a, mark_word)
  }
  x_load_d(x, RDI, SECT_BSS, v.argv)
  call_l(a, mark_word)
  // trace: pop an object, mark what it refers to
  let trace = new_label(a)
  let traced = new_label(a)
  place(a, trace)
  map_set(x.import_slots, "#pos:trace", a_pos(a))
  alu_rm(a, ALU_CMP, R14, R15, TCB_MSTACK)
  jcc(a, CC_BE, traced)
  sub_ri(a, R14, 8)
  load(a, RBX, R14, 0)                  // the object
  rt_gc_scan(x, types_off, mark_word)
  jmp(a, trace)
  place(a, traced)
  map_set(x.import_slots, "#pos:traced", a_pos(a))
  // an overflowed mark stack: every marked object is scanned again
  let no_over = new_label(a)
  load(a, RAX, R15, TCB_OVER)
  test_rr(a, RAX, RAX)
  jcc(a, CC_E, no_over)
  store_i(a, R15, TCB_OVER, 0)
  rt_gc_walk(x, sz_off, 1, types_off, mark_word)
  jmp(a, trace)
  place(a, no_over)
  map_set(x.import_slots, "#pos:no_over", a_pos(a))
  // sweep: free lists are built again; marks are cleared
  lea(a, RDI, R15, TCB_FREE)
  mov_ri(a, RCX, 8 * GC_CLASSES)
  mov_ri(a, RAX, 0)
  rep_stosb(a)
  store_i(a, R15, TCB_LIVE, 0)
  rt_gc_walk(x, sz_off, 2, types_off, mark_word)
  // the next limit: twice what is alive, at least 8 MiB
  load(a, RAX, R15, TCB_LIVE)
  alu_rr(a, ALU_ADD, RAX, RAX)
  mov_ri(a, RCX, GC_MIN_LIMIT)
  cmp_rr(a, RAX, RCX)
  cmov(a, CC_L, RAX, RCX)
  store(a, R15, TCB_GCLIMIT, RAX)
  store_i(a, R15, TCB_SINCE, 0)
  if a.arch == ARCH_A64 { for r in [A_L27, A_L26, A_L25, A_L24] { pop_r(a, r) } }
  pop_r(a, R14)
  pop_r(a, R13)
  pop_r(a, R12)
  pop_r(a, RBX)
  ret(a)
}

// Marks what the object in RBX refers to (inline; uses RAX, RCX, RDX, RDI, R8-R13).
fn rt_gc_scan(x: XGen, types_off: Int, mark_word: Int) {
  let a = x.a
  let done = new_label(a)
  load32(a, RAX, RBX, 0)                // type
  cmp_ri(a, RAX, len(x.m.types))
  jcc(a, CC_AE, done)
  x_lea_d(x, R11, SECT_DATA, types_off)
  shift_i(a, 4, RAX, 4, true)
  alu_rr(a, ALU_ADD, R11, RAX)
  load32(a, RCX, R11, 0)                // kind
  let arr = new_label(a)
  cmp_ri(a, RCX, 2)
  jcc(a, CC_E, arr)
  test_rr(a, RCX, RCX)
  jcc(a, CC_NE, done)
  // a struct: its list of reference fields
  load32(a, R12, R11, 4)
  x_lea_d(x, RAX, SECT_DATA, 0)
  alu_rr(a, ALU_ADD, R12, RAX)
  load32(a, R13, R12, 0)                // count
  let fl = new_label(a)
  place(a, fl)
  test_rr(a, R13, R13)
  jcc(a, CC_E, done)
  add_ri(a, R12, 4)
  load32(a, RAX, R12, 0)
  alu_rr(a, ALU_ADD, RAX, RBX)
  load(a, RDI, RAX, 0)
  call_l(a, mark_word)
  sub_ri(a, R13, 1)
  jmp(a, fl)
  // an array of references: every element
  place(a, arr)
  load(a, R13, RBX, 8)
  lea(a, R12, RBX, 16)
  let el = new_label(a)
  place(a, el)
  test_rr(a, R13, R13)
  jcc(a, CC_E, done)
  load(a, RDI, R12, 0)
  call_l(a, mark_word)
  add_ri(a, R12, 8)
  sub_ri(a, R13, 1)
  jmp(a, el)
  place(a, done)
}

// Walks every object of every page in use (inline). mode 1: scan each marked object
// again (after a mark stack overflow); mode 2: sweep (count marked, clear marks, free
// the rest into the lists, release unmarked large objects).
fn rt_gc_walk(x: XGen, sz_off: Int, mode: Int, types_off: Int, mark_word: Int) {
  let a = x.a
  let v = rt_vars(x)
  let g = gc_vars(x)
  // RBX = object, R12 = page index, R13 = end of the page's objects; R9 / R10 saved on the stack
  let pl = new_label(a)
  let pd = new_label(a)
  let next_p = new_label(a)
  mov_ri(a, R12, 0)
  place(a, pl)
  x_load_d(x, RAX, SECT_BSS, g.next_page)
  cmp_rr(a, R12, RAX)
  jcc(a, CC_AE, pd)
  x_lea_d(x, R11, SECT_BSS, g.pages)
  alu_rr(a, ALU_ADD, R11, R12)
  load8(a, R8, R11, 0)
  test_rr(a, R8, R8)
  jcc(a, CC_E, next_p)
  // the owner after the kind (new_page writes them the other way round)
  mem_fence(a)
  x_lea_d(x, R11, SECT_BSS, g.owners)
  alu_rr(a, ALU_ADD, R11, R12)
  load8(a, R11, R11, 0)
  alu_rm(a, ALU_CMP, R11, R15, TCB_SLOT)
  jcc(a, CC_NE, next_p)
  mov_rr(a, RBX, R12)
  shift_i(a, 4, RBX, 16, true)
  x_load_d(x, RAX, SECT_BSS, v.heap_base)
  alu_rr(a, ALU_ADD, RBX, RAX)
  let large = new_label(a)
  cmp_ri(a, R8, 254)
  jcc(a, CC_E, large)
  cmp_ri(a, R8, GC_CLASSES)
  jcc(a, CC_A, next_p)
  // small objects: the class size in R9 (kept on the stack across calls)
  x_lea_d(x, R11, SECT_DATA, sz_off)
  lea(a, R9, R8, -1)
  shift_i(a, 4, R9, 2, true)
  alu_rr(a, ALU_ADD, R11, R9)
  load32(a, R9, R11, 0)
  lea(a, R13, RBX, 0)
  mov_ri(a, RAX, GC_PAGE)
  alu_rr(a, ALU_ADD, R13, RAX)
  alu_rr(a, ALU_SUB, R13, R9)           // last object start
  push_r(a, R9)
  push_r(a, R8)
  let ol = new_label(a)
  let od = new_label(a)
  let onext = new_label(a)
  place(a, ol)
  cmp_rr(a, RBX, R13)
  jcc(a, CC_A, od)
  load(a, RAX, RBX, 0)
  mov_ri(a, RCX, GC_FREE)
  if mode == 1 {
    cmp_rr(a, RAX, RCX)
    jcc(a, CC_E, onext)
    mov_ri(a, RCX, GC_MARK)
    test_rr(a, RAX, RCX)
    jcc(a, CC_E, onext)
    push_r(a, RBX)
    push_r(a, R12)
    push_r(a, R13)
    push_r(a, RAX)
    rt_gc_scan(x, types_off, mark_word)
    pop_r(a, RAX)
    pop_r(a, R13)
    pop_r(a, R12)
    pop_r(a, RBX)
  } else {
    let fr = new_label(a)
    cmp_rr(a, RAX, RCX)
    jcc(a, CC_E, fr)
    mov_ri(a, RCX, GC_MARK)
    test_rr(a, RAX, RCX)
    jcc(a, CC_E, fr)
    // alive: clear the mark, count it
    not_r(a, RCX)
    alu_rr(a, ALU_AND, RAX, RCX)
    store(a, RBX, 0, RAX)
    load(a, RAX, RSP, 8)
    load(a, RCX, R15, TCB_LIVE)
    alu_rr(a, ALU_ADD, RCX, RAX)
    store(a, R15, TCB_LIVE, RCX)
    jmp(a, onext)
    place(a, fr)
    // free: onto the list of its class
    mov_ri(a, RCX, GC_FREE)
    store(a, RBX, 0, RCX)
    load(a, RAX, RSP, 0)                // kind = class + 1
    lea(a, RAX, RAX, -1)
    shift_i(a, 4, RAX, 3, true)
    lea(a, R11, R15, TCB_FREE)
    alu_rr(a, ALU_ADD, R11, RAX)
    load(a, RCX, R11, 0)
    store(a, RBX, 8, RCX)
    store(a, R11, 0, RBX)
  }
  place(a, onext)
  load(a, RAX, RSP, 8)
  alu_rr(a, ALU_ADD, RBX, RAX)
  jmp(a, ol)
  place(a, od)
  pop_r(a, R8)
  pop_r(a, R9)
  jmp(a, next_p)
  // a large object
  place(a, large)
  load(a, RAX, RBX, 0)
  mov_ri(a, RCX, GC_MARK)
  if mode == 1 {
    test_rr(a, RAX, RCX)
    jcc(a, CC_E, next_p)
    push_r(a, R12)
    push_r(a, RBX)
    rt_gc_scan(x, types_off, mark_word)
    pop_r(a, RBX)
    pop_r(a, R12)
  } else {
    let lfree = new_label(a)
    test_rr(a, RAX, RCX)
    jcc(a, CC_E, lfree)
    not_r(a, RCX)
    alu_rr(a, ALU_AND, RAX, RCX)
    store(a, RBX, 0, RAX)
    // count its pages as alive
    lea(a, RDX, R12, 1)
    let cl = new_label(a)
    let cd = new_label(a)
    place(a, cl)
    x_load_d(x, RAX, SECT_BSS, g.next_page)
    cmp_rr(a, RDX, RAX)
    jcc(a, CC_AE, cd)
    x_lea_d(x, R11, SECT_BSS, g.pages)
    alu_rr(a, ALU_ADD, R11, RDX)
    load8(a, RAX, R11, 0)
    cmp_ri(a, RAX, 253)
    jcc(a, CC_NE, cd)
    add_ri(a, RDX, 1)
    jmp(a, cl)
    place(a, cd)
    mov_rr(a, RAX, RDX)
    alu_rr(a, ALU_SUB, RAX, R12)
    shift_i(a, 4, RAX, 16, true)
    load(a, RCX, R15, TCB_LIVE)
    alu_rr(a, ALU_ADD, RCX, RAX)
    store(a, R15, TCB_LIVE, RCX)
    jmp(a, next_p)
    // not alive: all its pages become unused. Under the page lock: another thread's
    // new_page reads these bytes, and must not take a page this loop then marks unused
    place(a, lfree)
    gc_lock(x, g.lock)
    x_lea_d(x, R11, SECT_BSS, g.pages)
    alu_rr(a, ALU_ADD, R11, R12)
    mov_ri(a, RAX, 0)
    store8(a, R11, 0, RAX)
    let fl = new_label(a)
    let fd = new_label(a)
    place(a, fl)
    add_ri(a, R11, 1)
    lea(a, RDX, R11, 0)
    x_lea_d(x, RCX, SECT_BSS, g.pages)
    alu_rr(a, ALU_SUB, RDX, RCX)
    x_load_d(x, RCX, SECT_BSS, g.next_page)
    cmp_rr(a, RDX, RCX)
    jcc(a, CC_AE, fd)
    load8(a, RAX, R11, 0)
    cmp_ri(a, RAX, 253)
    jcc(a, CC_NE, fd)
    mov_ri(a, RAX, 0)
    store8(a, R11, 0, RAX)
    jmp(a, fl)
    place(a, fd)
    gc_unlock(x, g.lock)
  }
  place(a, next_p)
  add_ri(a, R12, 1)
  jmp(a, pl)
  place(a, pd)
}

// takes the spin lock at bss offset `l` (uses RAX)
fn gc_lock(x: XGen, l: Int) {
  let a = x.a
  let spin = new_label(a)
  let got = new_label(a)
  place(a, spin)
  mov_ri(a, RAX, 1)
  x_lea_d(x, R11, SECT_BSS, l)
  xchg_m32(a, R11, 0, RAX)
  test_rr32(a, RAX, RAX)
  jcc(a, CC_E, got)
  pause_op(a)
  jmp(a, spin)
  place(a, got)
}

fn gc_unlock(x: XGen, l: Int) {
  let a = x.a
  mov_ri(a, RAX, 0)
  x_lea_d(x, R11, SECT_BSS, l)
  xchg_m32(a, R11, 0, RAX)
}
