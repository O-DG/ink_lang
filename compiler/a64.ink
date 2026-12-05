// AArch64 (ARM64) code for the native back end. The translator and the runtime are
// written against the x86-64 instructions of x64.ink; with `a.arch == ARCH_A64` each of
// those functions emits AArch64 instructions that do the same, so the same generators
// make ARM64 executables:
//
// - the x86 registers live in fixed AArch64 registers (a64_reg); RSP is x28, a stack
//   pointer of our own: push, pop, call and ret keep the x86 stack layout (return
//   address at [RSP], 8-byte pushes), so frames, saved registers and call paths work
//   unchanged. The machine's SP is only used by the operating system.
// - x16, x17 and v16 are scratch registers for the instructions that need more than
//   one AArch64 instruction.
// - flags: AArch64 compares set N, Z and V like x86; the carry is inverted after a
//   subtraction, and floating-point compares and multiplications differ. a.fmode
//   records what set the flags last, and a condition is translated accordingly.
// - x86 system calls go through a routine of the runtime (a.sys_l) that maps the
//   x86-64 Linux numbers and arguments to AArch64 Linux ones.

const ARCH_X64: Int = 0
const ARCH_A64: Int = 1

// what set the flags last
const FM_SUB: Int = 0       // cmp, sub, test, and, or, xor, neg
const FM_ADD: Int = 1       // add (the carry is not inverted)
const FM_FP: Int = 2        // a floating-point compare (ucomisd)
const FM_MUL: Int = 3       // imul: only overflow (O / NO) is defined

const A_X16: Int = 16
const A_X17: Int = 17
const A_XZR: Int = 31

// registers of local variables that exist only on AArch64 (x24..x27)
const A_L24: Int = 24
const A_L25: Int = 25
const A_L26: Int = 26
const A_L27: Int = 27

// the AArch64 register of x86 register r (or of A_L24..A_L27)
fn a64_reg(r: Int) -> Int {
  if r >= 24 { return r }
  let m = [0, 1, 2, 19, 28, 29, 6, 7, 8, 9, 10, 11, 20, 21, 22, 23]
  return m[r]
}

fn a_ins(a: Asm, w: Int) { a_u32(a, w) }

// AArch64 condition of x86 condition cc, given what set the flags
// (EQ 0, NE 1, HS 2, LO 3, MI 4, PL 5, VS 6, VC 7, HI 8, LS 9, GE 10, LT 11, GT 12, LE 13)
fn a64_cond(a: Asm, cc: Int) -> Int {
  if a.fmode == FM_MUL {
    if cc == CC_O { return 1 }
    if cc == CC_NO { return 0 }
    panic("a64: condition " + Str(cc) + " after a multiplication")
  }
  if a.fmode == FM_FP {
    // below: less or unordered (LT); above or equal: ordered (GE); equal: ordered (EQ),
    // with P / NP (unordered) as VS / VC
    let m = [-1, -1, 11, 10, 0, 1, 13, 12, -1, -1, 6, 7, -1, -1, -1, -1]
    if m[cc] < 0 { panic("a64: condition " + Str(cc) + " after a floating-point compare") }
    return m[cc]
  }
  if cc == CC_P || cc == CC_NP { panic("a64: parity after an integer operation") }
  if a.fmode == FM_ADD {
    if cc == CC_B { return 2 }
    if cc == CC_AE { return 3 }
    if cc == CC_BE || cc == CC_A { panic("a64: unsigned condition after an addition") }
  }
  let m = [6, 7, 3, 2, 0, 1, 9, 8, 4, 5, -1, -1, 11, 10, 13, 12]
  return m[cc]
}

// ---- constants and moves ------------------------------------------------------------

// rd = v (64 bits), with movz or movn and movk
fn a64_imm(a: Asm, rd: Int, v: Int) {
  var zeros = 0
  var ones = 0
  for k in 0..4 {
    let h = (v >> (16 * k)) & 0xFFFF
    if h == 0 { zeros += 1 }
    if h == 0xFFFF { ones += 1 }
  }
  let fill = ones > zeros ? 0xFFFF : 0
  var first = true
  for k in 0..4 {
    let h = (v >> (16 * k)) & 0xFFFF
    if h != fill || (k == 3 && first) {
      if first {
        if fill == 0 {
          a_ins(a, 0xD2800000 | (k << 21) | (h << 5) | rd)                   // movz
        } else {
          a_ins(a, 0x92800000 | (k << 21) | ((h ^ 0xFFFF) << 5) | rd)        // movn
        }
        first = false
      } else {
        a_ins(a, 0xF2800000 | (k << 21) | (h << 5) | rd)                     // movk
      }
    }
  }
}

// rd = v in exactly 4 instructions (for code whose size must be known)
fn a64_imm4(a: Asm, rd: Int, v: Int) {
  a_ins(a, 0xD2800000 | ((v & 0xFFFF) << 5) | rd)
  for k in 1..4 { a_ins(a, 0xF2800000 | (k << 21) | (((v >> (16 * k)) & 0xFFFF) << 5) | rd) }
}

fn a64_mov(a: Asm, rd: Int, rn: Int) {
  if rd != rn { a_ins(a, 0xAA0003E0 | (rn << 16) | rd) }                     // orr rd, xzr, rn
}

fn a64_mov32(a: Asm, rd: Int, rn: Int) { a_ins(a, 0x2A0003E0 | (rn << 16) | rd) }

// ---- memory ------------------------------------------------------------------------

const A_LDR64: Int = 0xF9400000
const A_STR64: Int = 0xF9000000
const A_LDR32: Int = 0xB9400000
const A_STR32: Int = 0xB9000000
const A_LDRSW: Int = 0xB9800000
const A_LDRB: Int = 0x39400000
const A_STRB: Int = 0x39000000
const A_LDRSB: Int = 0x39800000
const A_LDRH: Int = 0x79400000
const A_STRH: Int = 0x79000000
const A_LDRSH: Int = 0x79800000
const A_LDRD: Int = 0xFD400000
const A_STRD: Int = 0xFD000000

// A load or store: op = the unsigned-offset opcode, size = the access size in bytes.
// [rn + disp] with a scaled 12-bit offset, an unscaled 9-bit one, or through x16.
fn a64_ldst(a: Asm, op: Int, size: Int, rt: Int, rn: Int, disp: Int) {
  if disp >= 0 && disp % size == 0 && disp / size < 4096 {
    a_ins(a, op | ((disp / size) << 10) | (rn << 5) | rt)
  } else if disp >= -256 && disp < 256 {
    a_ins(a, (op - 0x01000000) | ((disp & 511) << 12) | (rn << 5) | rt)
  } else {
    a64_imm(a, A_X16, disp)
    a_ins(a, 0x8B000000 | (A_X16 << 16) | (rn << 5) | A_X16)                 // add x16, rn, x16
    a_ins(a, op | (A_X16 << 5) | rt)
  }
}

// ---- arithmetic ---------------------------------------------------------------------

// register form of an ALU operation, rd = rn op rm (sets the flags like x86)
fn a64_alu3(a: Asm, op: Int, rd: Int, rn: Int, rm: Int, wide: Bool) {
  var base = 0
  if op == ALU_ADD { base = 0xAB000000 }           // adds
  else if op == ALU_SUB { base = 0xEB000000 }      // subs
  else if op == ALU_AND { base = 0xEA000000 }      // ands
  else if op == ALU_OR { base = 0xAA000000 }       // orr
  else if op == ALU_XOR { base = 0xCA000000 }      // eor
  else if op == ALU_CMP { base = 0xEB000000 }      // subs xzr
  else { panic("a64: ALU operation " + Str(op)) }
  if !wide { base = base & 0x7FFFFFFF }
  var d = rd
  if op == ALU_CMP { d = A_XZR }
  a_ins(a, base | (rm << 16) | (rn << 5) | d)
  if op == ALU_OR || op == ALU_XOR {
    // x86 sets the flags here too: tst rd, rd
    var t = 0xEA000000 | (d << 16) | (d << 5) | A_XZR
    if !wide { t = t & 0x7FFFFFFF }
    a_ins(a, t)
  }
  a.fmode = op == ALU_ADD ? FM_ADD : FM_SUB
}

fn a64_alu_rr(a: Asm, op: Int, dst: Int, src: Int, wide: Bool) {
  let d = a64_reg(dst)
  a64_alu3(a, op, d, d, a64_reg(src), wide)
}

fn a64_alu_ri(a: Asm, op: Int, dst: Int, v: Int) {
  let d = a64_reg(dst)
  if (op == ALU_ADD || op == ALU_SUB || op == ALU_CMP) && v >= 0 && v < 4096 {
    var base = 0xB1000000                          // adds imm
    if op != ALU_ADD { base = 0xF1000000 }         // subs imm
    var rd = d
    if op == ALU_CMP { rd = A_XZR }
    a_ins(a, base | (v << 10) | (d << 5) | rd)
    a.fmode = op == ALU_ADD ? FM_ADD : FM_SUB
    return
  }
  a64_imm(a, A_X17, v)
  a64_alu3(a, op, d, d, A_X17, true)
}

fn a64_alu_rm(a: Asm, op: Int, dst: Int, base: Int, disp: Int) {
  a64_ldst(a, A_LDR64, 8, A_X17, a64_reg(base), disp)
  let d = a64_reg(dst)
  a64_alu3(a, op, d, d, A_X17, true)
}

fn a64_alu_mi(a: Asm, op: Int, base: Int, disp: Int, v: Int) {
  let b = a64_reg(base)
  a64_ldst(a, A_LDR64, 8, A_X17, b, disp)
  a64_imm(a, A_X16, v)
  a64_alu3(a, op, A_X17, A_X17, A_X16, true)
  if op != ALU_CMP { a64_ldst(a, A_STR64, 8, A_X17, b, disp) }
}

fn a64_test(a: Asm, x: Int, y: Int, wide: Bool) {
  var w = 0xEA000000 | (a64_reg(y) << 16) | (a64_reg(x) << 5) | A_XZR       // ands xzr
  if !wide { w = w & 0x7FFFFFFF }
  a_ins(a, w)
  a.fmode = FM_SUB
}

fn a64_store_i(a: Asm, base: Int, disp: Int, v: Int) {
  if v == 0 {
    a64_ldst(a, A_STR64, 8, A_XZR, a64_reg(base), disp)
  } else {
    a64_imm(a, A_X17, v)
    a64_ldst(a, A_STR64, 8, A_X17, a64_reg(base), disp)
  }
}

fn a64_lea(a: Asm, dst: Int, base: Int, disp: Int) {
  let d = a64_reg(dst)
  let b = a64_reg(base)
  if disp >= 0 && disp < 4096 {
    a_ins(a, 0x91000000 | (disp << 10) | (b << 5) | d)                       // add imm
  } else if disp < 0 && disp > -4096 {
    a_ins(a, 0xD1000000 | ((0 - disp) << 10) | (b << 5) | d)                 // sub imm
  } else {
    a64_imm(a, A_X16, disp)
    a_ins(a, 0x8B000000 | (A_X16 << 16) | (b << 5) | d)                      // add d, b, x16
  }
}

// rd = the address of label l: adrp + add, resolved by a_finish (fixup kind 3)
fn a64_adr_label(a: Asm, rd: Int, l: Int) {
  push(a.fixups, Fixup(at: len(a.code), label: l, kind: 3))
  a_ins(a, 0x90000000 | rd)                                                  // adrp
  a_ins(a, 0x91000000 | (rd << 5) | rd)                                      // add rd, rd, #lo12
}

// dst = dst * src (n * m into d); the flags tell whether the product overflowed
fn a64_imul(a: Asm, d: Int, n: Int, m: Int, wide: Bool) {
  if wide {
    a_ins(a, 0x9B407C00 | (m << 16) | (n << 5) | A_X16)                      // smulh x16, n, m
    a_ins(a, 0x9B007C00 | (m << 16) | (n << 5) | d)                          // mul d, n, m
    a_ins(a, 0xEB800000 | (d << 16) | (63 << 10) | (A_X16 << 5) | A_XZR)     // cmp x16, d, asr #63
  } else {
    a_ins(a, 0x9B207C00 | (m << 16) | (n << 5) | A_X16)                      // smull x16, wn, wm
    a64_mov32(a, d, A_X16)
    a_ins(a, 0xEB200000 | (A_X16 << 16) | (6 << 13) | (A_X16 << 5) | A_XZR)  // cmp x16, w16, sxtw
  }
  a.fmode = FM_MUL
}

// x86 division: RAX = RAX / r, RDX = RAX % r (the generators check for 0 and overflow first)
fn a64_div(a: Asm, r: Int, signed: Bool, wide: Bool) {
  let m = a64_reg(r)
  var div = signed ? 0x9AC00C00 : 0x9AC00800                                 // sdiv / udiv
  var msub = 0x9B008000
  if !wide {
    div = div & 0x7FFFFFFF
    msub = msub & 0x7FFFFFFF
  }
  a_ins(a, div | (m << 16) | (0 << 5) | A_X16)                               // x16 = x0 / m
  a_ins(a, msub | (m << 16) | (0 << 10) | (A_X16 << 5) | 2)                  // x2 = x0 - x16 * m
  if wide { a64_mov(a, 0, A_X16) } else { a64_mov32(a, 0, A_X16) }
}

// shift r by RCX (x1): 0 rol, 1 ror, 4 shl, 5 shr, 7 sar
fn a64_shift_cl(a: Asm, digit: Int, r: Int, wide: Bool) {
  let d = a64_reg(r)
  var base = 0
  var count = 1
  if digit == 0 {
    // rol by n = ror by -n
    a_ins(a, 0xCB000000 | (1 << 16) | (A_XZR << 5) | A_X16)                  // sub x16, xzr, x1
    count = A_X16
    base = 0x9AC02C00                                                        // rorv
  } else if digit == 1 { base = 0x9AC02C00 }
  else if digit == 4 { base = 0x9AC02000 }                                   // lslv
  else if digit == 5 { base = 0x9AC02400 }                                   // lsrv
  else if digit == 7 { base = 0x9AC02800 }                                   // asrv
  else { panic("a64: shift " + Str(digit)) }
  if !wide { base = base & 0x7FFFFFFF }
  a_ins(a, base | (count << 16) | (d << 5) | d)
}

// ubfm (unsigned) / sbfm
fn a64_bfm(a: Asm, unsigned: Bool, wide: Bool, d: Int, n: Int, immr: Int, imms: Int) {
  var base = unsigned ? 0xD3400000 : 0x93400000
  if !wide { base = unsigned ? 0x53000000 : 0x13000000 }
  a_ins(a, base | (immr << 16) | (imms << 10) | (n << 5) | d)
}

fn a64_shift_i(a: Asm, digit: Int, r: Int, n: Int, wide: Bool) {
  let d = a64_reg(r)
  let bits = wide ? 64 : 32
  let s = n % bits
  if s == 0 { return }
  if digit == 0 || digit == 1 {
    // ror #k = extr d, d, d, #k
    let k = digit == 0 ? bits - s : s
    let base = wide ? 0x93C00000 : 0x13800000
    a_ins(a, base | (d << 16) | (k << 10) | (d << 5) | d)
  } else if digit == 4 {
    a64_bfm(a, true, wide, d, d, (bits - s) % bits, bits - 1 - s)            // lsl
  } else if digit == 5 {
    a64_bfm(a, true, wide, d, d, s, bits - 1)                                // lsr
  } else {
    a64_bfm(a, false, wide, d, d, s, bits - 1)                               // asr
  }
}

// lzcnt (0xBD), tzcnt (0xBC), popcnt (0xB8)
fn a64_bitcount(a: Asm, op: Int, dst: Int, src: Int, wide: Bool) {
  let d = a64_reg(dst)
  let n = a64_reg(src)
  let sf = wide ? 0x80000000 : 0
  if op == 0xBD {
    a_ins(a, 0x5AC01000 | sf | (n << 5) | d)                                 // clz
  } else if op == 0xBC {
    a_ins(a, 0x5AC00000 | sf | (n << 5) | A_X16)                             // rbit
    a_ins(a, 0x5AC01000 | sf | (A_X16 << 5) | d)                             // clz
  } else {
    // through the vector unit: fmov d16, x (s16, w); cnt v16.8b; addv b16; fmov x, d16
    if wide { a_ins(a, 0x9E670000 | (n << 5) | 16) } else { a_ins(a, 0x1E270000 | (n << 5) | 16) }
    a_ins(a, 0x0E205800 | (16 << 5) | 16)
    a_ins(a, 0x0E31B800 | (16 << 5) | 16)
    a_ins(a, 0x9E660000 | (16 << 5) | d)
  }
}

fn a64_setcc(a: Asm, cc: Int, dst: Int) {
  let c = a64_cond(a, cc)
  a_ins(a, 0x9A9F07E0 | ((c ^ 1) << 12) | a64_reg(dst))                     // cset = csinc d, xzr, xzr, !c
}

fn a64_cmov(a: Asm, cc: Int, dst: Int, src: Int) {
  let c = a64_cond(a, cc)
  let d = a64_reg(dst)
  a_ins(a, 0x9A800000 | (d << 16) | (c << 12) | (a64_reg(src) << 5) | d)    // csel d, src, d, c
}

// ---- control --------------------------------------------------------------------------

fn a64_b(a: Asm, l: Int) {
  push(a.fixups, Fixup(at: len(a.code), label: l, kind: 1))
  a_ins(a, 0x14000000)                                                       // b
}

fn a64_jcc(a: Asm, cc: Int, l: Int) {
  let c = a64_cond(a, cc)
  // b.!c +8; b l (any distance)
  a_ins(a, 0x54000000 | (2 << 5) | (c ^ 1))
  a64_b(a, l)
}

// push the return address (the instruction after the branch) and branch
fn a64_call_l(a: Asm, l: Int) {
  a_ins(a, 0x10000000 | (3 << 5) | A_X17)                                    // adr x17, #12
  a_ins(a, 0xF8000C00 | ((-8 & 511) << 12) | (28 << 5) | A_X17)              // str x17, [x28, #-8]!
  a64_b(a, l)
}

fn a64_call_reg(a: Asm, r: Int) {
  a_ins(a, 0x10000000 | (3 << 5) | A_X17)
  a_ins(a, 0xF8000C00 | ((-8 & 511) << 12) | (28 << 5) | A_X17)
  a_ins(a, 0xD61F0000 | (r << 5))                                            // br r
}

fn a64_ret(a: Asm) {
  a_ins(a, 0xF8400400 | (8 << 12) | (28 << 5) | A_X17)                       // ldr x17, [x28], #8
  a_ins(a, 0xD61F0000 | (A_X17 << 5))                                        // br x17
}

fn a64_push(a: Asm, r: Int) {
  a_ins(a, 0xF8000C00 | ((-8 & 511) << 12) | (28 << 5) | a64_reg(r))
}

fn a64_pop(a: Asm, r: Int) {
  a_ins(a, 0xF8400400 | (8 << 12) | (28 << 5) | a64_reg(r))
}

// rep movsb (RCX bytes from [RSI] to [RDI]) and rep stosb (AL into RCX bytes at [RDI])
fn a64_rep(a: Asm, stos: Bool) {
  a_ins(a, 0xB4000000 | (5 << 5) | 1)                                        // cbz x1, +20
  if stos {
    a_ins(a, 0xD503201F)                                                     // nop
    a_ins(a, 0x38000400 | (1 << 12) | (7 << 5) | 0)                          // strb w0, [x7], #1
  } else {
    a_ins(a, 0x38400400 | (1 << 12) | (6 << 5) | A_X16)                      // ldrb w16, [x6], #1
    a_ins(a, 0x38000400 | (1 << 12) | (7 << 5) | A_X16)                      // strb w16, [x7], #1
  }
  a_ins(a, 0xD1000000 | (1 << 10) | (1 << 5) | 1)                            // sub x1, x1, #1
  a_ins(a, 0x14000000 | (-4 & 0x3FFFFFF))                                    // b -16
}

// ---- floating point ----------------------------------------------------------------------

// scalar double (or single) arithmetic, by x86 opcode: 0x58 add, 0x59 mul, 0x5C sub,
// 0x5E div, 0x5D min, 0x5F max, 0x51 sqrt
fn a64_fop(a: Asm, op: Int, x: Int, y: Int, double: Bool) {
  let t = double ? 0x400000 : 0
  if op == 0x51 {
    a_ins(a, 0x1E21C000 | t | (y << 5) | x)                                  // fsqrt
    return
  }
  var opc = 0
  if op == 0x58 { opc = 0x2800 }       // fadd
  else if op == 0x59 { opc = 0x0800 }  // fmul
  else if op == 0x5C { opc = 0x3800 }  // fsub
  else if op == 0x5E { opc = 0x1800 }  // fdiv
  else if op == 0x5D { opc = 0x5800 }  // fmin
  else if op == 0x5F { opc = 0x4800 }  // fmax
  else { panic("a64: floating-point operation " + Str(op)) }
  a_ins(a, 0x1E200000 | t | (y << 16) | opc | (x << 5) | x)
}

fn a64_fcmp(a: Asm, x: Int, y: Int, double: Bool) {
  let t = double ? 0x400000 : 0
  a_ins(a, 0x1E202000 | t | (y << 16) | (x << 5))                            // fcmp
  a.fmode = FM_FP
}

// fmov v16, x16 (double) or s16, w16 (single)
fn a64_fmov_v16(a: Asm, double: Bool) {
  if double { a_ins(a, 0x9E670000 | (A_X16 << 5) | 16) } else { a_ins(a, 0x1E270000 | (A_X16 << 5) | 16) }
}

// x86 cvttsd2si: truncation, and the smallest Int for NaN or out of range (AArch64 saturates)
fn a64_cvtt(a: Asm, r: Int, x: Int, double: Bool) {
  let d = a64_reg(r)
  let t = double ? 0x400000 : 0
  a_ins(a, (double ? 0x9E780000 : 0x9E380000) | (x << 5) | d)                // fcvtzs
  // out of range above: v >= 2^63
  a64_imm4(a, A_X16, double ? 0x43E0000000000000 : 0x5F000000)
  a64_fmov_v16(a, double)
  a_ins(a, 0x1E202000 | t | (16 << 16) | (x << 5))                           // fcmp x, v16
  a_ins(a, 0x54000000 | (8 << 5) | 10)                                       // b.ge +32: the smallest Int
  // in range: v >= -2^63 (false for NaN)
  a64_imm4(a, A_X16, double ? -4332462841530417152 : 0xDF000000)
  a64_fmov_v16(a, double)
  a_ins(a, 0x1E202000 | t | (16 << 16) | (x << 5))
  a_ins(a, 0x54000000 | (5 << 5) | 10)                                       // b.ge +20: done
  a64_imm4(a, d, -9223372036854775807 - 1)
}

// roundsd: 0 nearest even (frintn), 1 floor (frintm), 2 ceil (frintp), 3 truncate (frintz)
fn a64_round(a: Asm, x: Int, y: Int, mode: Int, double: Bool) {
  let t = double ? 0x400000 : 0
  let ops = [0x1E244000, 0x1E254000, 0x1E24C000, 0x1E25C000]
  a_ins(a, ops[mode] | t | (y << 5) | x)
}

// group 3: 2 not, 3 neg, 4 mul (RDX:RAX = RAX * r, unsigned), 6 div, 7 idiv
fn a64_grp3(a: Asm, digit: Int, r: Int, wide: Bool) {
  let d = a64_reg(r)
  let sf = wide ? 0x80000000 : 0
  if digit == 2 {
    a_ins(a, 0x2A2003E0 | sf | (d << 16) | d)                                // mvn = orn d, xzr, d
  } else if digit == 3 {
    a_ins(a, 0x6B0003E0 | sf | (d << 16) | d)                                // negs = subs d, xzr, d
    a.fmode = FM_SUB
  } else if digit == 4 {
    if wide {
      a_ins(a, 0x9BC07C00 | (d << 16) | (0 << 5) | A_X16)                    // umulh x16, x0, d
      a_ins(a, 0x9B007C00 | (d << 16) | (0 << 5) | 0)                        // mul x0, x0, d
      a64_mov(a, 2, A_X16)
    } else {
      a_ins(a, 0x9BA07C00 | (d << 16) | (0 << 5) | A_X16)                    // umull x16, w0, wd
      a64_mov32(a, 0, A_X16)
      a64_bfm(a, true, true, 2, A_X16, 32, 63)                               // lsr x2, x16, #32
    }
  } else if digit == 6 || digit == 7 {
    a64_div(a, r, digit == 7, wide)
  } else {
    panic("a64: group 3 operation " + Str(digit))
  }
}

// x16 = base + disp
fn a64_lea_x16(a: Asm, base: Int, disp: Int) {
  let b = a64_reg(base)
  if disp >= 0 && disp < 4096 {
    a_ins(a, 0x91000000 | (disp << 10) | (b << 5) | A_X16)
  } else {
    a64_imm(a, A_X16, disp)
    a_ins(a, 0x8B000000 | (b << 16) | (A_X16 << 5) | A_X16)
  }
}
