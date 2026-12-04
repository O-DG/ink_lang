// An x86-64 assembler: the instructions the native back end needs, encoded into
// a byte array, with labels that are resolved when the code is finished.
//
// Registers are numbers: RAX 0, RCX 1, RDX 2, RBX 3, RSP 4, RBP 5, RSI 6, RDI 7,
// R8 to R15 are 8 to 15. XMM registers have their own numbers 0 to 15.
// A memory operand is a base register and a 32-bit displacement: [base + disp].

const RAX: Int = 0
const RCX: Int = 1
const RDX: Int = 2
const RBX: Int = 3
const RSP: Int = 4
const RBP: Int = 5
const RSI: Int = 6
const RDI: Int = 7
const R8: Int = 8
const R9: Int = 9
const R10: Int = 10
const R11: Int = 11
const R12: Int = 12
const R13: Int = 13
const R14: Int = 14
const R15: Int = 15

// condition codes (the low nibble of Jcc / SETcc)
const CC_O: Int = 0
const CC_NO: Int = 1
const CC_B: Int = 2
const CC_AE: Int = 3
const CC_E: Int = 4
const CC_NE: Int = 5
const CC_BE: Int = 6
const CC_A: Int = 7
const CC_S: Int = 8
const CC_NS: Int = 9
const CC_P: Int = 10
const CC_NP: Int = 11
const CC_L: Int = 12
const CC_GE: Int = 13
const CC_LE: Int = 14
const CC_G: Int = 15

// ALU operations: the /digit of the 0x81 group and the base opcode of the r/m,r form
const ALU_ADD: Int = 0
const ALU_OR: Int = 1
const ALU_AND: Int = 4
const ALU_SUB: Int = 5
const ALU_XOR: Int = 6
const ALU_CMP: Int = 7

// A place in the code that refers to a label: a 32-bit offset relative to the end
// of the field (at + 4), or (abs) a 64-bit absolute address added to a base later.
struct Fixup { at: Int, label: Int }

struct Asm {
  code: [Int],
  labels: [Int],          // position of each label, -1 while not placed
  fixups: [Fixup]
}

fn asm_new() -> Asm {
  let code: [Int] = []
  let labels: [Int] = []
  let fixups: [Fixup] = []
  return Asm(code: code, labels: labels, fixups: fixups)
}

fn a_pos(a: Asm) -> Int { return len(a.code) }

fn a_byte(a: Asm, b: Int) { push(a.code, b & 255) }

fn a_u32(a: Asm, v: Int) {
  for k in 0..4 { push(a.code, (v >> (8 * k)) & 255) }
}

fn a_u64(a: Asm, v: Int) {
  for k in 0..8 { push(a.code, (v >> (8 * k)) & 255) }
}

fn patch_u32(code: [Int], at: Int, v: Int) {
  for k in 0..4 { code[at + k] = (v >> (8 * k)) & 255 }
}

fn new_label(a: Asm) -> Int {
  push(a.labels, -1)
  return len(a.labels) - 1
}

fn place(a: Asm, l: Int) { a.labels[l] = len(a.code) }

// A rel32 field that refers to label l.
fn a_rel(a: Asm, l: Int) {
  push(a.fixups, Fixup(at: len(a.code), label: l))
  a_u32(a, 0)
}

// Resolves every label reference; false if a label was never placed.
fn a_finish(a: Asm) -> Bool {
  for f in a.fixups {
    let target = a.labels[f.label]
    if target < 0 { return false }
    patch_u32(a.code, f.at, target - (f.at + 4))
  }
  return true
}

fn fits32(v: Int) -> Bool { return v >= -2147483648 && v <= 2147483647 }
fn fits8(v: Int) -> Bool { return v >= -128 && v <= 127 }

// REX prefix: w = 64-bit operand, r = extension of ModRM.reg, b = of ModRM.rm / base.
// `force` emits it even when all bits are zero (byte registers SPL..DIL).
fn rex(a: Asm, w: Bool, r: Int, b: Int, force: Bool) {
  var v = 64
  if w { v = v | 8 }
  if r >= 8 { v = v | 4 }
  if b >= 8 { v = v | 1 }
  if v != 64 || force { a_byte(a, v) }
}

// ModRM (+ SIB + displacement) for [base + disp] with `reg` in ModRM.reg.
fn mem(a: Asm, reg: Int, base: Int, disp: Int) {
  let r = reg & 7
  let b = base & 7
  if disp == 0 && b != 5 {
    a_byte(a, (r << 3) | b)
    if b == 4 { a_byte(a, 36) }
  } else if fits8(disp) {
    a_byte(a, 64 | (r << 3) | b)
    if b == 4 { a_byte(a, 36) }
    a_byte(a, disp)
  } else {
    a_byte(a, 128 | (r << 3) | b)
    if b == 4 { a_byte(a, 36) }
    a_u32(a, disp)
  }
}

fn modrr(a: Asm, reg: Int, rm: Int) { a_byte(a, 192 | ((reg & 7) << 3) | (rm & 7)) }

// ---- moves -------------------------------------------------------------------

fn mov_rr(a: Asm, dst: Int, src: Int) {
  if dst == src { return }
  rex(a, true, src, dst, false)
  a_byte(a, 137)
  modrr(a, src, dst)
}

fn mov_ri(a: Asm, dst: Int, v: Int) {
  if v == 0 {
    // xor r32, r32 (also clears the upper half)
    rex(a, false, dst, dst, false)
    a_byte(a, 49)
    modrr(a, dst, dst)
  } else if v > 0 && v <= 4294967295 {
    rex(a, false, 0, dst, false)
    a_byte(a, 184 + (dst & 7))
    a_u32(a, v)
  } else if fits32(v) {
    rex(a, true, 0, dst, false)
    a_byte(a, 199)
    modrr(a, 0, dst)
    a_u32(a, v)
  } else {
    rex(a, true, 0, dst, false)
    a_byte(a, 184 + (dst & 7))
    a_u64(a, v)
  }
}

// dst = [base + disp] (64 bits)
fn load(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, 139)
  mem(a, dst, base, disp)
}

// [base + disp] = src (64 bits)
fn store(a: Asm, base: Int, disp: Int, src: Int) {
  rex(a, true, src, base, false)
  a_byte(a, 137)
  mem(a, src, base, disp)
}

// dst = zero-extended 32 bits at [base + disp]
fn load32(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, false, dst, base, false)
  a_byte(a, 139)
  mem(a, dst, base, disp)
}

// dst = sign-extended 32 bits at [base + disp]
fn load32s(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, 99)
  mem(a, dst, base, disp)
}

fn store32(a: Asm, base: Int, disp: Int, src: Int) {
  rex(a, false, src, base, false)
  a_byte(a, 137)
  mem(a, src, base, disp)
}

// dst = zero-extended byte at [base + disp]
fn load8(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, false, dst, base, false)
  a_byte(a, 15)
  a_byte(a, 182)
  mem(a, dst, base, disp)
}

// dst = sign-extended byte at [base + disp]
fn load8s(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, 15)
  a_byte(a, 190)
  mem(a, dst, base, disp)
}

fn store8(a: Asm, base: Int, disp: Int, src: Int) {
  rex(a, false, src, base, src >= 4)
  a_byte(a, 136)
  mem(a, src, base, disp)
}

// dst = zero-extended 16 bits at [base + disp]
fn load16(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, false, dst, base, false)
  a_byte(a, 15)
  a_byte(a, 183)
  mem(a, dst, base, disp)
}

fn load16s(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, 15)
  a_byte(a, 191)
  mem(a, dst, base, disp)
}

fn store16(a: Asm, base: Int, disp: Int, src: Int) {
  a_byte(a, 102)
  rex(a, false, src, base, false)
  a_byte(a, 137)
  mem(a, src, base, disp)
}

// [base + disp] = imm32 sign-extended to 64 bits
fn store_i(a: Asm, base: Int, disp: Int, v: Int) {
  rex(a, true, 0, base, false)
  a_byte(a, 199)
  mem(a, 0, base, disp)
  a_u32(a, v)
}

fn lea(a: Asm, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, 141)
  mem(a, dst, base, disp)
}

// dst = address of label l (RIP-relative)
fn lea_label(a: Asm, dst: Int, l: Int) {
  rex(a, true, dst, 0, false)
  a_byte(a, 141)
  a_byte(a, ((dst & 7) << 3) | 5)
  a_rel(a, l)
}

// dst = [label l] (64 bits, RIP-relative)
fn load_label(a: Asm, dst: Int, l: Int) {
  rex(a, true, dst, 0, false)
  a_byte(a, 139)
  a_byte(a, ((dst & 7) << 3) | 5)
  a_rel(a, l)
}

// [label l] = src (64 bits, RIP-relative)
fn store_label(a: Asm, l: Int, src: Int) {
  rex(a, true, src, 0, false)
  a_byte(a, 137)
  a_byte(a, ((src & 7) << 3) | 5)
  a_rel(a, l)
}

// call [label l]: an indirect call through a pointer stored at a label (an import slot)
fn call_label_ind(a: Asm, l: Int) {
  a_byte(a, 255)
  a_byte(a, 21)
  a_rel(a, l)
}

// ---- arithmetic --------------------------------------------------------------

fn alu_rr(a: Asm, op: Int, dst: Int, src: Int) {
  rex(a, true, src, dst, false)
  a_byte(a, op * 8 + 1)
  modrr(a, src, dst)
}

fn alu_rr32(a: Asm, op: Int, dst: Int, src: Int) {
  rex(a, false, src, dst, false)
  a_byte(a, op * 8 + 1)
  modrr(a, src, dst)
}

fn alu_ri(a: Asm, op: Int, dst: Int, v: Int) {
  rex(a, true, 0, dst, false)
  if fits8(v) {
    a_byte(a, 131)
    modrr(a, op, dst)
    a_byte(a, v)
  } else {
    a_byte(a, 129)
    modrr(a, op, dst)
    a_u32(a, v)
  }
}

// op [base + disp], imm (64 bits)
fn alu_mi(a: Asm, op: Int, base: Int, disp: Int, v: Int) {
  rex(a, true, 0, base, false)
  if fits8(v) {
    a_byte(a, 131)
    mem(a, op, base, disp)
    a_byte(a, v)
  } else {
    a_byte(a, 129)
    mem(a, op, base, disp)
    a_u32(a, v)
  }
}

// op dst, [base + disp] (64 bits)
fn alu_rm(a: Asm, op: Int, dst: Int, base: Int, disp: Int) {
  rex(a, true, dst, base, false)
  a_byte(a, op * 8 + 3)
  mem(a, dst, base, disp)
}

fn add_ri(a: Asm, dst: Int, v: Int) { if v != 0 { alu_ri(a, ALU_ADD, dst, v) } }
fn sub_ri(a: Asm, dst: Int, v: Int) { if v != 0 { alu_ri(a, ALU_SUB, dst, v) } }
fn cmp_ri(a: Asm, dst: Int, v: Int) { alu_ri(a, ALU_CMP, dst, v) }
fn cmp_rr(a: Asm, x: Int, y: Int) { alu_rr(a, ALU_CMP, x, y) }

fn test_rr(a: Asm, x: Int, y: Int) {
  rex(a, true, y, x, false)
  a_byte(a, 133)
  modrr(a, y, x)
}

fn test_rr32(a: Asm, x: Int, y: Int) {
  rex(a, false, y, x, false)
  a_byte(a, 133)
  modrr(a, y, x)
}

fn imul_rr(a: Asm, dst: Int, src: Int) {
  rex(a, true, dst, src, false)
  a_byte(a, 15)
  a_byte(a, 175)
  modrr(a, dst, src)
}

fn imul_rr32(a: Asm, dst: Int, src: Int) {
  rex(a, false, dst, src, false)
  a_byte(a, 15)
  a_byte(a, 175)
  modrr(a, dst, src)
}

// dst = src * imm32
fn imul_rri(a: Asm, dst: Int, src: Int, v: Int) {
  rex(a, true, dst, src, false)
  if fits8(v) {
    a_byte(a, 107)
    modrr(a, dst, src)
    a_byte(a, v)
  } else {
    a_byte(a, 105)
    modrr(a, dst, src)
    a_u32(a, v)
  }
}

// group 3 (0xF7): 2 not, 3 neg, 4 mul, 6 div, 7 idiv
fn grp3(a: Asm, digit: Int, r: Int, wide: Bool) {
  rex(a, wide, 0, r, false)
  a_byte(a, 247)
  modrr(a, digit, r)
}

fn neg(a: Asm, r: Int) { grp3(a, 3, r, true) }
fn not_r(a: Asm, r: Int) { grp3(a, 2, r, true) }
fn idiv(a: Asm, r: Int) { grp3(a, 7, r, true) }
fn div_r(a: Asm, r: Int) { grp3(a, 6, r, true) }
fn idiv32(a: Asm, r: Int) { grp3(a, 7, r, false) }
fn div32(a: Asm, r: Int) { grp3(a, 6, r, false) }

fn cqo(a: Asm) {
  a_byte(a, 72)
  a_byte(a, 153)
}

fn cdq(a: Asm) { a_byte(a, 153) }

// shifts by CL (group 2, 0xD3): 0 rol, 1 ror, 4 shl, 5 shr, 7 sar
fn shift_cl(a: Asm, digit: Int, r: Int, wide: Bool) {
  rex(a, wide, 0, r, false)
  a_byte(a, 211)
  modrr(a, digit, r)
}

fn shift_i(a: Asm, digit: Int, r: Int, n: Int, wide: Bool) {
  rex(a, wide, 0, r, false)
  a_byte(a, 193)
  modrr(a, digit, r)
  a_byte(a, n)
}

// count leading / trailing zeros and population count (lzcnt, tzcnt, popcnt: F3 0F BD/BC/B8)
fn bitcount(a: Asm, op: Int, dst: Int, src: Int, wide: Bool) {
  a_byte(a, 243)
  rex(a, wide, dst, src, false)
  a_byte(a, 15)
  a_byte(a, op)
  modrr(a, dst, src)
}

// dst (64) = sign-extended low 32 bits of src
fn movsxd(a: Asm, dst: Int, src: Int) {
  rex(a, true, dst, src, false)
  a_byte(a, 99)
  modrr(a, dst, src)
}

// dst = low 32 bits of src, zero-extended
fn mov32(a: Asm, dst: Int, src: Int) {
  rex(a, false, src, dst, false)
  a_byte(a, 137)
  modrr(a, src, dst)
}

// sign-extend the low byte / 16 bits of src into dst (64 bits)
fn movsx8(a: Asm, dst: Int, src: Int) {
  rex(a, true, dst, src, true)
  a_byte(a, 15)
  a_byte(a, 190)
  modrr(a, dst, src)
}

fn movsx16(a: Asm, dst: Int, src: Int) {
  rex(a, true, dst, src, false)
  a_byte(a, 15)
  a_byte(a, 191)
  modrr(a, dst, src)
}

// dst = 1 if the condition holds, else 0 (64 bits)
fn setcc(a: Asm, cc: Int, dst: Int) {
  rex(a, false, 0, dst, dst >= 4)
  a_byte(a, 15)
  a_byte(a, 144 + cc)
  modrr(a, 0, dst)
  // movzx dst32, dst8
  rex(a, false, dst, dst, dst >= 4)
  a_byte(a, 15)
  a_byte(a, 182)
  modrr(a, dst, dst)
}

// dst = src if the condition holds
fn cmov(a: Asm, cc: Int, dst: Int, src: Int) {
  rex(a, true, dst, src, false)
  a_byte(a, 15)
  a_byte(a, 64 + cc)
  modrr(a, dst, src)
}

// ---- control -----------------------------------------------------------------

fn jmp(a: Asm, l: Int) {
  a_byte(a, 233)
  a_rel(a, l)
}

fn jcc(a: Asm, cc: Int, l: Int) {
  a_byte(a, 15)
  a_byte(a, 128 + cc)
  a_rel(a, l)
}

fn call_l(a: Asm, l: Int) {
  a_byte(a, 232)
  a_rel(a, l)
}

fn call_r(a: Asm, r: Int) {
  rex(a, false, 0, r, false)
  a_byte(a, 255)
  modrr(a, 2, r)
}

fn jmp_r(a: Asm, r: Int) {
  rex(a, false, 0, r, false)
  a_byte(a, 255)
  modrr(a, 4, r)
}

fn ret(a: Asm) { a_byte(a, 195) }

fn push_r(a: Asm, r: Int) {
  rex(a, false, 0, r, false)
  a_byte(a, 80 + (r & 7))
}

fn pop_r(a: Asm, r: Int) {
  rex(a, false, 0, r, false)
  a_byte(a, 88 + (r & 7))
}

fn syscall_op(a: Asm) {
  a_byte(a, 15)
  a_byte(a, 5)
}

fn ud2(a: Asm) {
  a_byte(a, 15)
  a_byte(a, 11)
}

// rep movsb: copies RCX bytes from [RSI] to [RDI]
fn rep_movsb(a: Asm) {
  a_byte(a, 243)
  a_byte(a, 164)
}

// rep stosb: stores AL into RCX bytes at [RDI]
fn rep_stosb(a: Asm) {
  a_byte(a, 243)
  a_byte(a, 170)
}

// ---- floating point (SSE2, scalar double) ------------------------------------

fn sse(a: Asm, prefix: Int, op: Int, x: Int, rm: Int, wide: Bool) {
  if prefix != 0 { a_byte(a, prefix) }
  rex(a, wide, x, rm, false)
  a_byte(a, 15)
  a_byte(a, op)
  modrr(a, x, rm)
}

// xmm = r (bits), r = xmm (bits)
fn movq_xr(a: Asm, x: Int, r: Int) { sse(a, 102, 110, x, r, true) }
fn movq_rx(a: Asm, r: Int, x: Int) { sse(a, 102, 126, x, r, true) }
// xmm = 32 bits of r, r = 32 bits of xmm
fn movd_xr(a: Asm, x: Int, r: Int) { sse(a, 102, 110, x, r, false) }
fn movd_rx(a: Asm, r: Int, x: Int) { sse(a, 102, 126, x, r, false) }

// scalar double: 0x58 add, 0x59 mul, 0x5C sub, 0x5D min, 0x5E div, 0x5F max, 0x51 sqrt
fn sd_op(a: Asm, op: Int, x: Int, y: Int) { sse(a, 242, op, x, y, false) }
// scalar single: the same opcodes with F3
fn ss_op(a: Asm, op: Int, x: Int, y: Int) { sse(a, 243, op, x, y, false) }

// compare doubles, setting ZF/PF/CF (unordered: all three)
fn ucomisd(a: Asm, x: Int, y: Int) { sse(a, 102, 46, x, y, false) }
fn ucomiss(a: Asm, x: Int, y: Int) { sse(a, 0, 46, x, y, false) }

// xmm = (double) r (signed 64-bit)
fn cvtsi2sd(a: Asm, x: Int, r: Int) { sse(a, 242, 42, x, r, true) }
// r = (int64) xmm, truncated (0x8000000000000000 if out of range)
fn cvttsd2si(a: Asm, r: Int, x: Int) { sse(a, 242, 44, r, x, true) }
fn cvtss2sd(a: Asm, x: Int, y: Int) { sse(a, 243, 90, x, y, false) }
fn cvtsd2ss(a: Asm, x: Int, y: Int) { sse(a, 242, 90, x, y, false) }
fn cvtsi2ss(a: Asm, x: Int, r: Int) { sse(a, 243, 42, x, r, true) }
fn cvttss2si(a: Asm, r: Int, x: Int) { sse(a, 243, 44, r, x, true) }

// roundsd x, y, mode (SSE4.1): 0 nearest even, 1 floor, 2 ceil, 3 truncate
fn roundsd(a: Asm, x: Int, y: Int, mode: Int) {
  a_byte(a, 102)
  rex(a, false, x, y, false)
  a_byte(a, 15)
  a_byte(a, 58)
  a_byte(a, 11)
  modrr(a, x, y)
  a_byte(a, mode)
}

fn roundss(a: Asm, x: Int, y: Int, mode: Int) {
  a_byte(a, 102)
  rex(a, false, x, y, false)
  a_byte(a, 15)
  a_byte(a, 58)
  a_byte(a, 10)
  modrr(a, x, y)
  a_byte(a, mode)
}

// xchg [base + disp], r (32 bits; always atomic)
fn xchg_m32(a: Asm, base: Int, disp: Int, r: Int) {
  rex(a, false, r, base, false)
  a_byte(a, 135)
  mem(a, r, base, disp)
}

// lock xadd [base + disp], r (64 bits): r gets the old value
fn lock_xadd(a: Asm, base: Int, disp: Int, r: Int) {
  a_byte(a, 240)
  rex(a, true, r, base, false)
  a_byte(a, 15)
  a_byte(a, 193)
  mem(a, r, base, disp)
}

fn pause_op(a: Asm) {
  a_byte(a, 243)
  a_byte(a, 144)
}

// xmm = [base + disp] (64-bit double); [base + disp] = xmm
fn movsd_load(a: Asm, x: Int, base: Int, disp: Int) {
  a_byte(a, 242)
  rex(a, false, x, base, false)
  a_byte(a, 15)
  a_byte(a, 16)
  mem(a, x, base, disp)
}

fn movsd_store(a: Asm, base: Int, disp: Int, x: Int) {
  a_byte(a, 242)
  rex(a, false, x, base, false)
  a_byte(a, 15)
  a_byte(a, 17)
  mem(a, x, base, disp)
}

// xmm = xmm (all 128 bits)
fn movapd(a: Asm, x: Int, y: Int) {
  if x != y { sse(a, 102, 40, x, y, false) }
}
