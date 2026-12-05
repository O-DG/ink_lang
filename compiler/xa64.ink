// The AArch64 Linux system call routine of the native back end. The runtime and
// lib/native.ink make x86-64 Linux system calls (number in RAX, arguments in RDI,
// RSI, RDX, R10, R8, R9); on AArch64 `syscall_op` branches here (bl), and this
// routine maps the number and the arguments to AArch64 Linux: x8 = number,
// x0..x5 = arguments, svc #0. Like the x86 instruction it changes only RAX (the
// result), RCX and R11 (and the scratch registers x16, x17, x30).
//
// System calls that AArch64 Linux does not have are made from others: poll (ppoll),
// dup2 (dup3), pause (ppoll), fork (clone). fstat and newfstatat return the
// generic stat layout: st_mode and st_nlink are moved to their x86-64 places.
// clone takes its last two arguments in the other order, and the new thread
// starts on its own stack (x28 = sp). openat's O_DIRECTORY and O_NOFOLLOW have other
// values (0x10000 and 0x20000 on x86-64, 0x4000 and 0x8000 on AArch64).

// x86-64 number -> AArch64 number (0: not available)
fn a64_sys_table() -> [Int] {
  let t = [0; 336]
  let pairs = [0, 63, 1, 64, 3, 57, 8, 62, 9, 222, 10, 226, 11, 215, 12, 214, 13, 134, 14, 135,
    15, 139, 16, 29, 17, 67, 18, 68, 20, 66, 24, 124, 25, 216, 28, 233, 32, 23, 35, 101, 39, 172, 41, 198,
    42, 203, 43, 202, 44, 206, 45, 207, 46, 211, 47, 212, 48, 210, 49, 200, 50, 201, 51, 204, 52, 205,
    53, 199, 54, 208, 55, 209, 59, 221, 60, 93, 61, 260, 62, 129, 63, 160, 72, 25, 74, 82, 77, 46, 79, 17,
    80, 49, 96, 169, 102, 174, 109, 154, 110, 173, 112, 157, 131, 132, 186, 178, 200, 130, 202, 98,
    217, 61, 218, 96, 228, 113, 230, 115, 231, 94, 234, 131, 257, 56, 258, 34, 263, 35, 264, 38,
    267, 78, 269, 48, 270, 72, 271, 73, 273, 99, 288, 242, 290, 19, 291, 20, 292, 24, 293, 59, 302, 261,
    318, 278, 332, 291]
  var k = 0
  while k < len(pairs) {
    t[pairs[k]] = pairs[k + 1]
    k += 2
  }
  return t
}

const A_RET: Int = 0xD65F03C0
const A_SVC: Int = 0xD4000001

// R8 back from our stack, and return
fn a64_sys_out(a: Asm) {
  a_ins(a, 0xF8400400 | (16 << 12) | (28 << 5) | 8)                          // ldr x8, [x28], #16
  a_ins(a, A_RET)
}

fn a64_bcond(a: Asm, cond: Int, l: Int) {
  a_ins(a, 0x54000000 | (2 << 5) | (cond ^ 1))
  a64_b(a, l)
}

// a cbz / cbnz / tbnz whose target is placed later: returns where to patch (a64_patch19)
fn a64_patch19(a: Asm, at: Int) {
  patch_u32(a.code, at, get_u32(a.code, at) | ((((a_pos(a) - at) >> 2) & 0x7FFFF) << 5))
}

fn a64_patch14(a: Asm, at: Int) {
  patch_u32(a.code, at, get_u32(a.code, at) | ((((a_pos(a) - at) >> 2) & 0x3FFF) << 5))
}

fn rt_a64_sys(x: XGen) {
  let a = x.a
  let table = new_label(a)
  let nosys = new_label(a)
  let poll = new_label(a)
  let dup2 = new_label(a)
  let pause = new_label(a)
  let fork = new_label(a)
  let clone = new_label(a)
  let stat5 = new_label(a)
  let stat262 = new_label(a)
  let openat = new_label(a)
  let tab = a64_sys_table()
  place(a, a.sys_l)
  a_ins(a, 0xF8000C00 | ((-16 & 511) << 12) | (28 << 5) | 8)                 // str x8, [x28, #-16]!
  // x16 = x86 number; x0..x5 = RDI, RSI, RDX, R10, R8, R9 (x2 is already RDX)
  a64_mov(a, A_X16, 0)
  a64_mov(a, 0, 7)
  a64_mov(a, 1, 6)
  a64_mov(a, 3, 10)
  a64_mov(a, 4, 8)
  a64_mov(a, 5, 9)
  let specials = [7, 33, 34, 57, 56, 5, 262, 257]
  let targets = [poll, dup2, pause, fork, clone, stat5, stat262, openat]
  for k in 0..len(specials) {
    a_ins(a, 0xF100001F | (specials[k] << 10) | (A_X16 << 5))                // cmp x16, #n
    a64_bcond(a, 0, targets[k])                                              // b.eq
  }
  a_ins(a, 0xF100001F | (len(tab) << 10) | (A_X16 << 5))                     // cmp x16, #len
  a64_bcond(a, 2, nosys)                                                     // b.hs
  a64_adr_label(a, A_X17, table)
  a_ins(a, 0x78607800 | (A_X16 << 16) | (A_X17 << 5) | 8)                    // ldrh w8, [x17, x16, lsl #1]
  let cbz_at = a_pos(a)
  a_ins(a, 0x34000000 | 8)                                                   // cbz w8, nosys
  a_ins(a, A_SVC)
  a64_sys_out(a)
  // not available: -ENOSYS
  place(a, nosys)
  a64_patch19(a, cbz_at)
  a64_imm(a, 0, -38)
  a64_sys_out(a)

  // poll(fds, n, ms) = ppoll(fds, n, ms < 0 ? NULL : &timespec, NULL, 0)
  place(a, poll)
  a_ins(a, 0xD1000000 | (16 << 10) | (28 << 5) | 28)                         // sub x28, x28, #16
  let tb_at = a_pos(a)
  a_ins(a, 0xB7F80000 | 2)                                                   // tbnz x2, #63, forever
  a64_imm(a, A_X17, 1000)
  a_ins(a, 0x9AC00C00 | (A_X17 << 16) | (2 << 5) | A_X16)                   // sdiv x16, x2, x17
  a_ins(a, 0x9B008000 | (A_X17 << 16) | (2 << 10) | (A_X16 << 5) | A_X17)    // msub x17, x16, x17, x2
  a64_ldst(a, A_STR64, 8, A_X16, 28, 0)                                      // tv_sec
  a64_imm(a, A_X16, 1000000)
  a_ins(a, 0x9B007C00 | (A_X16 << 16) | (A_X17 << 5) | A_X17)                // mul x17, x17, x16
  a64_ldst(a, A_STR64, 8, A_X17, 28, 8)                                      // tv_nsec
  a64_mov(a, 2, 28)
  let call_pp = new_label(a)
  a64_b(a, call_pp)
  a64_patch14(a, tb_at)
  a64_mov(a, 2, A_XZR)
  place(a, call_pp)
  a64_mov(a, 3, A_XZR)
  a64_mov(a, 4, A_XZR)
  a64_imm(a, 8, 73)
  a_ins(a, A_SVC)
  a_ins(a, 0x91000000 | (16 << 10) | (28 << 5) | 28)                         // add x28, x28, #16
  a64_sys_out(a)

  // dup2(old, new): new when old == new (dup3 would fail), else dup3(old, new, 0)
  place(a, dup2)
  let same = new_label(a)
  a_ins(a, 0xEB00001F | (1 << 16))                                           // cmp x0, x1
  a64_bcond(a, 0, same)
  a64_mov(a, 2, A_XZR)
  a64_imm(a, 8, 24)
  a_ins(a, A_SVC)
  a64_sys_out(a)
  place(a, same)
  a64_mov(a, 0, 1)
  a64_sys_out(a)

  // pause() = ppoll(NULL, 0, NULL, NULL, 0)
  place(a, pause)
  for r in [0, 1, 2, 3, 4] { a64_mov(a, r, A_XZR) }
  a64_imm(a, 8, 73)
  a_ins(a, A_SVC)
  a64_sys_out(a)

  // fork() = clone(SIGCHLD, 0, 0, 0, 0)
  place(a, fork)
  a64_imm(a, 0, 17)
  for r in [1, 2, 3, 4] { a64_mov(a, r, A_XZR) }
  a64_imm(a, 8, 220)
  a_ins(a, A_SVC)
  a64_sys_out(a)

  // clone(flags, stack, ptid, ctid (R10), tls (R8)) = clone(flags, stack, ptid, tls, ctid);
  // R8 is not taken from our stack (the new thread has another): it is in x4, then x3
  place(a, clone)
  a_ins(a, 0x91000000 | (16 << 10) | (28 << 5) | 28)                         // add x28, x28, #16
  a64_mov(a, 3, 4)
  a64_mov(a, 4, 10)
  a64_imm(a, 8, 220)
  a_ins(a, A_SVC)
  let cb_at = a_pos(a)
  a_ins(a, 0xB5000000)                                                       // cbnz x0, parent
  // the new thread: our stack 64 KiB below sp (C functions and signals use sp)
  a_ins(a, 0xD1400000 | (16 << 10) | (31 << 5) | 28)                         // sub x28, sp, #64 KiB
  a64_patch19(a, cb_at)
  a64_mov(a, 8, 3)
  a_ins(a, A_RET)

  // fstat(fd, buf) and newfstatat(dir, path, buf, flags): st_mode also at the x86 place
  place(a, stat5)
  a64_imm(a, 8, 80)
  a_ins(a, A_SVC)
  a64_fix_mode(a, 1)
  place(a, stat262)
  a64_imm(a, 8, 79)
  a_ins(a, A_SVC)
  a64_fix_mode(a, 2)

  // openat(dir, path, flags, mode): O_DIRECTORY and O_NOFOLLOW moved to their AArch64 bits
  place(a, openat)
  a64_bfm(a, true, true, A_X17, 2, 16, 17)                                   // ubfx x17, x2, #16, #2
  a64_bfm(a, true, true, A_X17, A_X17, 50, 49)                               // lsl x17, x17, #14
  a64_imm(a, A_X16, -196609)                                                 // ~0x30000
  a_ins(a, 0x8A000000 | (A_X16 << 16) | (2 << 5) | 2)                        // and x2, x2, x16
  a_ins(a, 0xAA000000 | (A_X17 << 16) | (2 << 5) | 2)                        // orr x2, x2, x17
  a64_imm(a, 8, 56)
  a_ins(a, A_SVC)
  a64_sys_out(a)

  // the table (in the code: read only), two numbers per word
  place(a, table)
  var k = 0
  while k < len(tab) {
    let hi = k + 1 < len(tab) ? tab[k + 1] : 0
    a_ins(a, tab[k] | (hi << 16))
    k += 2
  }
}

// after fstat / newfstatat (buffer in x(r)), when it worked: the x86-64 places of st_mode
// (u32 at 24) and st_nlink (u64 at 16); the generic layout has st_mode (u32) at 16 and
// st_nlink (u32) at 20
fn a64_fix_mode(a: Asm, r: Int) {
  a_ins(a, 0xB5000000 | (5 << 5))                                            // cbnz x0, +20
  a64_ldst(a, A_LDR32, 4, A_X16, r, 16)
  a64_ldst(a, A_LDR32, 4, A_X17, r, 20)
  a64_ldst(a, A_STR32, 4, A_X16, r, 24)
  a64_ldst(a, A_STR64, 8, A_X17, r, 16)
  a64_sys_out(a)
}

// ---- Windows on ARM64 ----------------------------------------------------------------

// A Windows function called the x86 way (arguments in RCX, RDX, R8, R9, R10, R11; with
// eight, the last two are 0): the arguments go to x0..x7, the call is made on the
// system's stack (sp), and RSI, RDI, XMM6 and XMM7, which x86 Windows keeps and ARM64
// Windows does not, are kept around it. The result is in RAX (x0).
fn a64_win_call(x: XGen, name: Str, nargs: Int, zero78: Bool) {
  let a = x.a
  a_ins(a, 0xA9BE1FE6)                                                       // stp x6, x7, [sp, #-32]!
  a_ins(a, 0x6D011FE6)                                                       // stp d6, d7, [sp, #16]
  a64_mov(a, 0, 1)
  a64_mov(a, 1, 2)
  a64_mov(a, 2, 8)
  a64_mov(a, 3, 9)
  a64_mov(a, 4, 10)
  a64_mov(a, 5, 11)
  if nargs == 8 && zero78 {
    a64_mov(a, 6, A_XZR)
    a64_mov(a, 7, A_XZR)
  }
  a64_import_addr(x, name)
  a_ins(a, 0xD63F0000 | (A_X16 << 5))                                        // blr x16
  a_ins(a, 0x6D411FE6)                                                       // ldp d6, d7, [sp, #16]
  a_ins(a, 0xA8C21FE6)                                                       // ldp x6, x7, [sp], #32
}

// The __win shim (number, a1 .. a10) in its frame (RBP): a1..a8 in x0..x7, a9 and a10
// on the system's stack; the address from the table at data offset t_off.
fn a64_win_dispatch(x: XGen, t_off: Int) {
  let a = x.a
  a_ins(a, 0xA9BE1FE6)                                                       // stp x6, x7, [sp, #-32]!
  a_ins(a, 0x6D011FE6)                                                       // stp d6, d7, [sp, #16]
  a_ins(a, 0xD10043FF)                                                       // sub sp, sp, #16
  for j in 9..11 {
    a64_ldst(a, A_LDR64, 8, A_X17, 29, 16 + 8 * j)
    a64_ldst(a, A_STR64, 8, A_X17, 31, 8 * (j - 9))
  }
  // the function: data[table + 4 * number] is the offset of its import slot
  a64_ldst(a, A_LDR64, 8, A_X17, 29, 16)
  a64_adr_d(x, A_X16, SECT_DATA, t_off)
  a_ins(a, 0xB8607800 | (A_X17 << 16) | (A_X16 << 5) | A_X17)                // ldr w17, [x16, x17, lsl #2]
  a64_adr_d(x, A_X16, SECT_DATA, 0)
  a_ins(a, 0xF8606800 | (A_X17 << 16) | (A_X16 << 5) | A_X16)                // ldr x16, [x16, x17]
  for j in 1..9 { a64_ldst(a, A_LDR64, 8, j - 1, 29, 16 + 8 * j) }
  a_ins(a, 0xD63F0000 | (A_X16 << 5))                                        // blr x16
  a_ins(a, 0x910043FF)                                                       // add sp, sp, #16
  a_ins(a, 0x6D411FE6)                                                       // ldp d6, d7, [sp, #16]
  a_ins(a, 0xA8C21FE6)                                                       // ldp x6, x7, [sp], #32
}
