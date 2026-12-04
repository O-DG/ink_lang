// Exact conversion of a decimal Float literal to IEEE-754 double bits
// (correctly rounded, round-half-to-even), using arbitrary-precision integers.

// ---- non-negative big integers: little-endian 30-bit limbs, no leading zeros ----

const LIMB: Int = 1073741824
const LIMB_MASK: Int = 1073741823

fn big_from(n: Int) -> [Int] {
  let a: [Int] = []
  var v = n
  while v > 0 {
    push(a, v & LIMB_MASK)
    v = v >> 30
  }
  return a
}

fn big_copy(a: [Int]) -> [Int] {
  let r: [Int] = []
  for x in a { push(r, x) }
  return r
}

// a = a * m + add, for 0 <= m <= 2^30 and 0 <= add < 2^30
fn big_muladd(a: [Int], m: Int, add: Int) {
  var carry = add
  for i in 0..len(a) {
    let t = a[i] * m + carry
    a[i] = t & LIMB_MASK
    carry = t >> 30
  }
  while carry > 0 {
    push(a, carry & LIMB_MASK)
    carry = carry >> 30
  }
}

fn big_shl(a: [Int], bits: Int) {
  var k = bits
  while k >= 30 {
    big_muladd(a, LIMB, 0)
    k -= 30
  }
  if k > 0 { big_muladd(a, 1 << k, 0) }
}

// a = a / 2
fn big_shr1(a: [Int]) {
  var carry = 0
  var i = len(a) - 1
  while i >= 0 {
    let t = a[i] + carry * LIMB
    a[i] = t >> 1
    carry = t & 1
    i -= 1
  }
  while len(a) > 0 && a[len(a) - 1] == 0 { let _ = pop(a) }
}

fn big_cmp(a: [Int], b: [Int]) -> Int {
  if len(a) != len(b) {
    if len(a) < len(b) { return -1 }
    return 1
  }
  var i = len(a) - 1
  while i >= 0 {
    if a[i] != b[i] {
      if a[i] < b[i] { return -1 }
      return 1
    }
    i -= 1
  }
  return 0
}

// a -= b, requires a >= b
fn big_sub(a: [Int], b: [Int]) {
  var borrow = 0
  for i in 0..len(a) {
    var t = a[i] - borrow
    if i < len(b) { t -= b[i] }
    if t < 0 {
      t += LIMB
      borrow = 1
    } else {
      borrow = 0
    }
    a[i] = t
  }
  while len(a) > 0 && a[len(a) - 1] == 0 { let _ = pop(a) }
}

fn big_bits(a: [Int]) -> Int {
  if len(a) == 0 { return 0 }
  var top = a[len(a) - 1]
  var n = (len(a) - 1) * 30
  while top > 0 {
    n += 1
    top = top >> 1
  }
  return n
}

fn big_mul_pow10(a: [Int], n: Int) {
  var k = n
  while k >= 9 {
    big_muladd(a, 1000000000, 0)
    k -= 9
  }
  while k > 0 {
    big_muladd(a, 10, 0)
    k -= 1
  }
}

// ---- decimal text -> double bits ------------------------------------------------

const F64_INF: Int = 9218868437227405312          // 0x7FF0000000000000
const F64_SIGN: Int = -9223372036854775808        // 0x8000000000000000

// Bits of the double nearest to the decimal literal `text`
// ([-]digits[.digits][e[+-]digits], as produced by the lexer).
fn float_bits(text: Str) -> Int {
  var i = 0
  var sign = 0
  if len(text) > 0 && text[0] == '-' {
    sign = F64_SIGN
    i = 1
  }
  let digits = big_from(0)
  var ndigits = 0          // significant digits accumulated
  var exp10 = 0
  var seen_point = false
  while i < len(text) && text[i] != 'e' && text[i] != 'E' {
    let ch = text[i]
    if ch == '.' {
      seen_point = true
    } else {
      let d = ch - '0'
      if ndigits < 800 {
        // digits beyond 800 cannot change the rounding of a double (they only
        // matter as "non-zero", which the sticky digit below records)
        if d != 0 || ndigits > 0 {
          big_muladd(digits, 10, d)
          ndigits += 1
        }
        if seen_point { exp10 -= 1 }
      } else {
        if d != 0 && len(digits) > 0 { digits[0] = digits[0] | 1 }
        if !seen_point { exp10 += 1 }
      }
    }
    i += 1
  }
  if i < len(text) {
    i += 1
    var eneg = false
    if i < len(text) && (text[i] == '+' || text[i] == '-') {
      eneg = text[i] == '-'
      i += 1
    }
    var e = 0
    while i < len(text) {
      if e < 100000 { e = e * 10 + (text[i] - '0') }
      i += 1
    }
    if eneg { exp10 -= e } else { exp10 += e }
  }
  if len(digits) == 0 { return sign }
  if ndigits + exp10 > 310 { return sign | F64_INF }
  if ndigits + exp10 < -330 { return sign }

  // value = num / den
  let num = digits
  let den = big_from(1)
  if exp10 >= 0 { big_mul_pow10(num, exp10) } else { big_mul_pow10(den, 0 - exp10) }

  // Scale so that the integer quotient q has 54 or 55 bits.
  let s = 54 - (big_bits(num) - big_bits(den))
  if s >= 0 { big_shl(num, s) } else { big_shl(den, 0 - s) }
  // q = floor(num / den) by binary long division (q < 2^56)
  big_shl(den, 56)
  var q = 0
  var bit = 56
  while bit >= 0 {
    if big_cmp(num, den) >= 0 {
      big_sub(num, den)
      q = q | (1 << bit)
    }
    big_shr1(den)
    bit -= 1
  }
  let sticky = len(num) > 0
  var nb = 0
  var t = q
  while t > 0 {
    nb += 1
    t = t >> 1
  }
  // value = q * 2^-s, in [2^ex, 2^(ex+1))
  var ex = nb - 1 - s
  var precision = 53
  if ex < -1022 { precision = 53 - (-1022 - ex) }
  let drop = nb - precision
  var m = 0
  if drop > nb {
    m = 0
  } else {
    var low = q
    if drop < 62 {
      m = q >> drop
      low = q & ((1 << drop) - 1)
    }
    let half = 1 << (drop - 1)
    if low > half || (low == half && (sticky || (m & 1) == 1)) { m += 1 }
  }
  if ex < -1022 { return sign | m } // subnormal (a carry into 2^52 gives the smallest normal)
  if m == 9007199254740992 {
    m = 4503599627370496
    ex += 1
  }
  if ex > 1023 { return sign | F64_INF }
  return sign | ((ex + 1023) << 52) | (m & 4503599627370495)
}
