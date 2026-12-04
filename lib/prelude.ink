// The Ink standard prelude, written in Ink itself.
// It is compiled together with every program; unused functions are removed.
// Functions starting with `__` are internal. `__xxx(...)` intrinsics are only
// available here, never in user code.
//
// Scratch linear memory layout (one 64 KiB page, used only for host I/O):
//   0..12   iovec {ptr, len} + result count      12..16  fd returned by path_open
//   16..24  clock / random result
//   24..28  panic message length      1024..4096  panic message bytes
//   32..40  stdin buffer {pos, end}   48..1008    path for path_open
//   4096..36864   output buffer       36864..65536  stdin buffer

fn __str_concat(a: Str, b: Str) -> Str {
  let la = len(a)
  let lb = len(b)
  let s = __str_new(la + lb)
  __str_copy(s, 0, a, 0, la)
  __str_copy(s, la, b, 0, lb)
  return s
}

// `a < b` and the like on strings: bytes in order, a prefix sorts first.
fn __str_cmp(a: Str, b: Str) -> Int {
  let la = len(a)
  let lb = len(b)
  var i = 0
  while i < la && i < lb {
    if a[i] != b[i] { return a[i] - b[i] }
    i += 1
  }
  return la - lb
}

fn __str_eq(a: Str, b: Str) -> Bool {
  let n = len(a)
  if n != len(b) { return false }
  for i in 0..n {
    if a[i] != b[i] { return false }
  }
  return true
}

fn __bool_to_str(b: Bool) -> Str {
  if b { return "true" }
  return "false"
}

fn __int_to_str(n: Int) -> Str {
  if n == 0 { return "0" }
  var digits = 0
  var t = n
  while t != 0 {
    t = t / 10
    digits += 1
  }
  var total = digits
  if n < 0 { total += 1 }
  let s = __str_new(total)
  var pos = total - 1
  var v = n
  while v != 0 {
    var d = v % 10
    if d < 0 { d = 0 - d }
    __str_set(s, pos, 48 + d)
    pos -= 1
    v = v / 10
  }
  if n < 0 { __str_set(s, 0, 45) }
  return s
}

// ---- arbitrary-precision helpers for exact Float formatting ----------------
// Non-negative big integers: little-endian arrays of 30-bit limbs, no leading
// zero limbs (zero is the empty array).

fn __big(n: Int) -> [Int] {
  let a: [Int] = []
  var v = n
  while v > 0 {
    push(a, v & 1073741823)
    v = v >> 30
  }
  return a
}

// a *= m, for 0 < m <= 2^30
fn __big_mul(a: [Int], m: Int) {
  var carry = 0
  for i in 0..len(a) {
    let t = a[i] * m + carry
    a[i] = t & 1073741823
    carry = t >> 30
  }
  while carry > 0 {
    push(a, carry & 1073741823)
    carry = carry >> 30
  }
}

fn __big_shl(a: [Int], bits: Int) {
  var k = bits
  while k >= 30 {
    __big_mul(a, 1073741824)
    k -= 30
  }
  if k > 0 { __big_mul(a, 1 << k) }
}

fn __big_mul_pow10(a: [Int], n: Int) {
  var k = n
  while k >= 9 {
    __big_mul(a, 1000000000)
    k -= 9
  }
  while k > 0 {
    __big_mul(a, 10)
    k -= 1
  }
}

fn __big_cmp(a: [Int], b: [Int]) -> Int {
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

fn __big_add(a: [Int], b: [Int]) -> [Int] {
  let r: [Int] = []
  var carry = 0
  let n = max(len(a), len(b))
  for i in 0..n {
    var t = carry
    if i < len(a) { t += a[i] }
    if i < len(b) { t += b[i] }
    push(r, t & 1073741823)
    carry = t >> 30
  }
  if carry > 0 { push(r, carry) }
  return r
}

// a -= b, requires a >= b
fn __big_sub(a: [Int], b: [Int]) {
  var borrow = 0
  for i in 0..len(a) {
    var t = a[i] - borrow
    if i < len(b) { t -= b[i] }
    if t < 0 {
      t += 1073741824
      borrow = 1
    } else {
      borrow = 0
    }
    a[i] = t
  }
  while len(a) > 0 && a[len(a) - 1] == 0 { let _ = pop(a) }
}

fn __zeros(n: Int) -> Str {
  let s = __str_new(n)
  for i in 0..n { __str_set(s, i, 48) }
  return s
}

// Exact shortest decimal representation that reads back as the same Float
// (Steele & White / Burger & Dybvig free-format algorithm).
fn __float_to_str(x: Float) -> Str {
  if x != x { return "nan" }
  if x == 0.0 {
    if 1.0 / x < 0.0 { return "-0.0" }
    return "0.0"
  }
  var a = x
  var sign = ""
  if x < 0.0 {
    a = 0.0 - x
    sign = "-"
  }
  if a > 1.7976931348623157e308 { return sign + "inf" }

  // a = f * 2^e exactly
  let bits = __f64_bits(a)
  let be = (bits >> 52) & 2047
  let frac = bits & 4503599627370495
  var f = frac
  var e = -1074
  if be != 0 {
    f = frac + 4503599627370496
    e = be - 1075
  }
  let even = f % 2 == 0
  let boundary = be > 1 && frac == 0

  var r = __big(f)
  var s = __big(1)
  var mp = __big(1)
  let mm = __big(1)
  if e >= 0 {
    if boundary {
      __big_shl(r, e + 2)
      __big_shl(s, 2)
      __big_shl(mp, e + 1)
    } else {
      __big_shl(r, e + 1)
      __big_shl(s, 1)
      __big_shl(mp, e)
    }
    __big_shl(mm, e)
  } else {
    if boundary {
      __big_shl(r, 2)
      __big_shl(s, 2 - e)
      __big_shl(mp, 1)
    } else {
      __big_shl(r, 1)
      __big_shl(s, 1 - e)
    }
  }

  // Estimate the decimal exponent (may be slightly low; fixed up below).
  var k = -1
  var t = a
  while t >= 10.0 {
    t = t / 10.0
    k += 1
  }
  while t < 1.0 {
    t = t * 10.0
    k -= 1
  }
  k -= 1
  if k >= 0 {
    __big_mul_pow10(s, k)
  } else {
    __big_mul_pow10(r, 0 - k)
    __big_mul_pow10(mp, 0 - k)
    __big_mul_pow10(mm, 0 - k)
  }
  while true {
    let c = __big_cmp(__big_add(r, mp), s)
    if c > 0 || (even && c == 0) {
      __big_mul(s, 10)
      k += 1
    } else {
      break
    }
  }

  // Generate digits: a = 0.d1 d2 d3 ... * 10^k
  let digits: [Int] = []
  while true {
    __big_mul(r, 10)
    __big_mul(mp, 10)
    __big_mul(mm, 10)
    var d = 0
    while __big_cmp(r, s) >= 0 {
      __big_sub(r, s)
      d += 1
    }
    let c1 = __big_cmp(r, mm)
    let c2 = __big_cmp(__big_add(r, mp), s)
    let low = c1 < 0 || (even && c1 == 0)
    let high = c2 > 0 || (even && c2 == 0)
    if !low && !high {
      push(digits, d)
      continue
    }
    if low && high {
      let c3 = __big_cmp(__big_add(r, r), s)
      if c3 > 0 || (c3 == 0 && d % 2 == 1) { d += 1 }
    } else if high {
      d += 1
    }
    push(digits, d)
    break
  }

  let n = len(digits)
  let ds = __str_new(n)
  for i in 0..n { __str_set(ds, i, 48 + digits[i]) }
  let e10 = k - 1
  if e10 >= 0 && e10 < 21 {
    if n <= e10 + 1 { return sign + ds + __zeros(e10 + 1 - n) + ".0" }
    return sign + substr(ds, 0, e10 + 1) + "." + substr(ds, e10 + 1, n)
  }
  if e10 < 0 && e10 >= -6 { return sign + "0." + __zeros(0 - e10 - 1) + ds }
  var m = substr(ds, 0, 1)
  if n > 1 { m = m + "." + substr(ds, 1, n) }
  return sign + m + "e" + __int_to_str(e10)
}

fn __panic_store(msg: Str) {
  var n = len(msg)
  if n > 3072 { n = 3072 }
  __mem32(24, n)
  for i in 0..n { __mem8(1024 + i, msg[i]) }
}

fn __write_all(fd: Int, ptr: Int, n: Int) uses io {
  var off = 0
  while off < n {
    __mem32(0, ptr + off)
    __mem32(4, n - off)
    let err = __fd_write(fd, 0, 1, 8)
    if err != 0 { return }
    let w = __load32(8)
    if w == 0 { return }
    off += w
  }
}

fn __emit(fd: Int, s: Str, newline: Bool) uses io {
  let n = len(s)
  var p = 4096
  for i in 0..n {
    __mem8(p, s[i])
    p += 1
    if p == 36864 {
      __write_all(fd, 4096, p - 4096)
      p = 4096
    }
  }
  if newline {
    __mem8(p, 10)
    p += 1
  }
  if p > 4096 { __write_all(fd, 4096, p - 4096) }
}

// ---- public standard functions --------------------------------------------

// Writes s followed by a newline to standard output.
fn print(s: Str) uses io { __emit(1, s, true) }

// Writes s to standard output without a newline.
fn write(s: Str) uses io { __emit(1, s, false) }

// Writes s followed by a newline to standard error.
fn eprint(s: Str) uses io { __emit(2, s, true) }

// Reads one line from standard input (without the line terminator).
// Returns none at end of input.
fn read_line() -> Str? uses io {
  let buf: [Int] = []
  var got = false
  while true {
    var pos = __load32(32)
    var end = __load32(36)
    if pos == end {
      __mem32(0, 36864)
      __mem32(4, 28672)
      let err = __fd_read(0, 0, 1, 8)
      let n = __load32(8)
      if err != 0 || n == 0 {
        if got { return some(from_bytes(buf)) }
        return none
      }
      pos = 0
      end = n
      __mem32(36, end)
    }
    let c = __load8(36864 + pos)
    __mem32(32, pos + 1)
    got = true
    if c == 10 {
      if len(buf) > 0 && buf[len(buf) - 1] == 13 { let _ = pop(buf) }
      return some(from_bytes(buf))
    }
    push(buf, c)
  }
}

// Reads up to n bytes from standard input (fewer only at end of input).
fn read_bytes(n: Int) -> Str uses io {
  let buf: [Int] = []
  while len(buf) < n {
    var pos = __load32(32)
    var end = __load32(36)
    if pos == end {
      __mem32(0, 36864)
      __mem32(4, min(28672, n - len(buf))) // never wait for more than was asked for
      let failed = __fd_read(0, 0, 1, 8)
      let got = __load32(8)
      if failed != 0 || got == 0 { break }
      pos = 0
      end = got
      __mem32(36, end)
    }
    push(buf, __load8(36864 + pos))
    __mem32(32, pos + 1)
  }
  return from_bytes(buf)
}

// Nanoseconds of a clock that only moves forward, from an arbitrary start:
// for measuring how long something takes (the difference of two readings).
fn clock_ns() -> Int uses time {
  let err = __clock(16)
  if err != 0 { return 0 }
  return __load64(16)
}

// The wall clock: milliseconds since 1970-01-01 00:00:00 UTC. It can jump when
// the system time is set; measure durations with clock_ns.
fn unix_ms() -> Int uses time {
  if __wall(16) != 0 { return 0 }
  return __load64(16) / 1000000
}

// Waits ms milliseconds (at most an hour per call).
fn sleep_ms(ms: Int) uses time {
  if ms > 0 && __sleep(ms) != 0 {
    // a host that cannot sleep (WebAssembly, JavaScript): wait on the clock
    let until = clock_ns() + min(ms, 3600000) * 1000000
    var now = clock_ns()
    while now < until && now != 0 { now = clock_ns() }
  }
}

// Tuples: `(A, B)` is Tuple2<A, B>, the value `(a, b)` is Tuple2(_0: a, _1: b) and
// `t.0` is the field _0.
struct Tuple2<A, B> { _0: A, _1: B }

struct Tuple3<A, B, C> { _0: A, _1: B, _2: C }

struct Tuple4<A, B, C, D> { _0: A, _1: B, _2: C, _3: D }

// A calendar date (proleptic Gregorian calendar).
struct Date { year: Int, month: Int, day: Int }

// The number of days from 1970-01-01 to the date (negative before it). The
// month and day are not checked: see date_valid.
fn date_days(d: Date) -> Int {
  var y = d.year
  if d.month <= 2 { y -= 1 }
  var era = y / 400
  if y % 400 < 0 { era -= 1 }
  let yoe = y - era * 400
  var mp = d.month - 3
  if d.month <= 2 { mp = d.month + 9 }
  let doy = (153 * mp + 2) / 5 + d.day - 1
  let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
  return era * 146097 + doe - 719468
}

// The date that is `days` days after 1970-01-01.
fn date_from_days(days: Int) -> Date {
  let z = days + 719468
  var era = z / 146097
  if z % 146097 < 0 { era -= 1 }
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let day = doy - (153 * mp + 2) / 5 + 1
  var month = mp + 3
  if mp >= 10 { month = mp - 9 }
  var year = yoe + era * 400
  if month <= 2 { year += 1 }
  return Date(year: year, month: month, day: day)
}

// Whether the date exists (month 1..12, a day that month has in that year).
fn date_valid(d: Date) -> Bool {
  if d.month < 1 || d.month > 12 || d.day < 1 || d.day > 31 { return false }
  let back = date_from_days(date_days(d))
  return back.year == d.year && back.month == d.month && back.day == d.day
}

// The day of the week: 0 = Monday ... 6 = Sunday.
fn date_weekday(d: Date) -> Int {
  let n = (date_days(d) + 3) % 7
  return n < 0 ? n + 7 : n
}

// The date `n` days later (earlier if n is negative).
fn date_add_days(d: Date, n: Int) -> Date { return date_from_days(date_days(d) + n) }

// "YYYY-MM-DD" as a date; none if the text is not that or the date does not exist.
fn parse_date(s: Str) -> Date? {
  if len(s) != 10 || s[4] != '-' || s[7] != '-' { return none }
  for i in [0, 1, 2, 3, 5, 6, 8, 9] {
    if s[i] < '0' || s[i] > '9' { return none }
  }
  let d = Date(year: parse_int(substr(s, 0, 4)) ?? 0, month: parse_int(substr(s, 5, 7)) ?? 0, day: parse_int(substr(s, 8, 10)) ?? 0)
  return date_valid(d) ? some(d) : none
}

// The date as "YYYY-MM-DD".
fn format_date(d: Date) -> Str {
  // a year before 0 is written with its sign in front: "-0001-12-31"
  let year = d.year < 0 ? "-" + pad_left(Str(0 - d.year), 4, '0') : pad_left(Str(d.year), 4, '0')
  return year + "-" + pad_left(Str(d.month), 2, '0') + "-" + pad_left(Str(d.day), 2, '0')
}

// unix_ms as a UTC date and time, "2026-12-02T04:06:32.441Z".
fn format_utc(ms: Int) -> Str {
  var days = ms / 86400000
  var rest = ms % 86400000
  if rest < 0 {
    rest += 86400000
    days -= 1
  }
  // days since 1970-01-01 to year, month, day (proleptic Gregorian calendar)
  let z = days + 719468
  var era = z / 146097
  if z % 146097 < 0 { era -= 1 }
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5 * doy + 2) / 153
  let day = doy - (153 * mp + 2) / 5 + 1
  var month = mp + 3
  if mp >= 10 { month = mp - 9 }
  var year = yoe + era * 400
  if month <= 2 { year += 1 }
  var ytext = pad_left(Str(abs(year)), 4, 48)
  if year < 0 { ytext = "-" + ytext }
  return ytext + "-" + pad_left(Str(month), 2, 48) + "-" + pad_left(Str(day), 2, 48) + "T" + pad_left(Str(rest / 3600000), 2, 48) + ":"
    + pad_left(Str(rest / 60000 % 60), 2, 48) + ":" + pad_left(Str(rest / 1000 % 60), 2, 48) + "." + pad_left(Str(rest % 1000), 3, 48) + "Z"
}

// Bytes [start, end) of s as a new string.
fn substr(s: Str, start: Int, end: Int) -> Str {
  if start < 0 || end > len(s) || start > end { panic("substr: range out of bounds") }
  let r = __str_new(end - start)
  __str_copy(r, 0, s, start, end - start)
  return r
}

// Builds a string from byte values (each must be 0..255).
fn from_bytes(a: [Int]) -> Str {
  let n = len(a)
  let s = __str_new(n)
  for i in 0..n {
    let b = a[i]
    if b < 0 || b > 255 { panic("from_bytes: byte value out of range 0..255") }
    __str_set(s, i, b)
  }
  return s
}

// The bytes of s as an array of Int (0..255).
fn bytes(s: Str) -> [Int] {
  let n = len(s)
  let a = [0; n]
  for i in 0..n { a[i] = s[i] }
  return a
}

// Concatenates parts, inserting sep between them. Linear time.
fn join(parts: [Str], sep: Str) -> Str {
  let n = len(parts)
  if n == 0 { return "" }
  let ls = len(sep)
  var total = ls * (n - 1)
  for part in parts { total += len(part) }
  let s = __str_new(total)
  var p = 0
  for i in 0..n {
    if i > 0 {
      __str_copy(s, p, sep, 0, ls)
      p += ls
    }
    let part2 = parts[i]
    __str_copy(s, p, part2, 0, len(part2))
    p += len(part2)
  }
  return s
}

// Index of the last occurrence of needle in s, or -1.
fn find_last(s: Str, needle: Str) -> Int {
  let m = len(needle)
  var i = len(s) - m
  while i >= 0 {
    var same = true
    for j in 0..m {
      if s[i + j] != needle[j] {
        same = false
        break
      }
    }
    if same { return i }
    i -= 1
  }
  return -1
}

// Index of the first occurrence of needle in s at or after start, or -1.
fn find(s: Str, needle: Str, start: Int) -> Int {
  let n = len(s)
  let m = len(needle)
  if start < 0 { return -1 }
  var i = start
  while i <= n - m {
    var j = 0
    while j < m && s[i + j] == needle[j] { j += 1 }
    if j == m { return i }
    i += 1
  }
  return -1
}

// Parses a decimal integer (optional leading '-'). Returns none if s is not a
// valid Int or does not fit in 64 bits.
fn parse_int(s: Str) -> Int? {
  let n = len(s)
  var i = 0
  var neg = false
  if n > 0 && s[0] == 45 {
    neg = true
    i = 1
  }
  if i == n { return none }
  var acc = 0
  while i < n {
    let d = s[i] - 48
    if d < 0 || d > 9 { return none }
    if acc < -922337203685477580 { return none }
    acc = acc * 10
    if acc < -9223372036854775808 + d { return none }
    acc -= d
    i += 1
  }
  if neg { return some(acc) }
  if acc == -9223372036854775808 { return none }
  return some(0 - acc)
}

fn abs(x: Int) -> Int {
  if x < 0 { return 0 - x }
  return x
}

fn min(a: Int, b: Int) -> Int {
  if a < b { return a }
  return b
}

fn max(a: Int, b: Int) -> Int {
  if a > b { return a }
  return b
}

// ---- more strings -----------------------------------------------------------

// Lexicographic byte comparison: negative, zero or positive.
fn compare(a: Str, b: Str) -> Int {
  let n = min(len(a), len(b))
  for i in 0..n {
    if a[i] != b[i] { return a[i] - b[i] }
  }
  return len(a) - len(b)
}

fn starts_with(s: Str, prefix: Str) -> Bool {
  let n = len(prefix)
  if n > len(s) { return false }
  for i in 0..n {
    if s[i] != prefix[i] { return false }
  }
  return true
}

fn ends_with(s: Str, suffix: Str) -> Bool {
  let n = len(suffix)
  let off = len(s) - n
  if off < 0 { return false }
  for i in 0..n {
    if s[off + i] != suffix[i] { return false }
  }
  return true
}

// The words of s: the parts between runs of spaces, tabs and line ends (no empty parts).
fn words(s: Str) -> [Str] {
  let out: [Str] = []
  var start = -1
  for i in 0..len(s) {
    let c = s[i]
    if c == ' ' || (c >= 9 && c <= 13) {
      if start >= 0 { push(out, substr(s, start, i)) }
      start = -1
    } else if start < 0 {
      start = i
    }
  }
  if start >= 0 { push(out, substr(s, start, len(s))) }
  return out
}

// The lines of s, without their line ends ("\n" or "\r\n"). A last line end
// does not start an empty line: lines("a\nb\n") is ["a", "b"].
fn lines(s: Str) -> [Str] {
  let out: [Str] = []
  var start = 0
  let n = len(s)
  for i in 0..n {
    if s[i] == '\n' {
      var end = i
      if end > start && s[end - 1] == '\r' { end -= 1 }
      push(out, substr(s, start, end))
      start = i + 1
    }
  }
  if start < n {
    var end = n
    if s[end - 1] == '\r' { end -= 1 }
    push(out, substr(s, start, end))
  }
  return out
}

// Splits s at every occurrence of sep (sep must not be empty).
fn split(s: Str, sep: Str) -> [Str] {
  if len(sep) == 0 { panic("split: separator must not be empty") }
  let out: [Str] = []
  var start = 0
  while true {
    let at = find(s, sep, start)
    if at < 0 {
      push(out, substr(s, start, len(s)))
      return out
    }
    push(out, substr(s, start, at))
    start = at + len(sep)
  }
}

// Removes leading and trailing spaces, tabs, carriage returns and newlines.
fn trim(s: Str) -> Str {
  var a = 0
  var b = len(s)
  while a < b && (s[a] == 32 || s[a] == 9 || s[a] == 10 || s[a] == 13) { a += 1 }
  while b > a && (s[b - 1] == 32 || s[b - 1] == 9 || s[b - 1] == 10 || s[b - 1] == 13) { b -= 1 }
  return substr(s, a, b)
}

// ---- env / rand / fs --------------------------------------------------------

// Command-line arguments passed to the program.
fn args() -> [Str] uses env {
  let out: [Str] = []
  if __args_sizes(0, 4) != 0 { return out }
  let argc = __load32(0)
  let size = __load32(4)
  if argc > 1000 || size > 28000 { panic("args: argument list too large") }
  if __args_get(4096, 8192) != 0 { return out }
  for i in 0..argc {
    var p = __load32(4096 + i * 4)
    let b: [Int] = []
    while __load8(p) != 0 {
      push(b, __load8(p))
      p += 1
    }
    push(out, from_bytes(b))
  }
  return out
}

// ---- network (native programs only) -----------------------------------------

// An open TCP connection (see net_connect). Its field is internal.
struct NetConn { id: Int }

fn __net_error(code: Int) -> Str {
  if code == -1 { return "connection not allowed (the host:port is not listed in INK_ALLOW_NET)" }
  if code == -2 { return "cannot resolve the host name" }
  if code == -4 { return "timed out" }
  if code == -5 { return "the connection is closed" }
  if code == -6 { return "too many open connections" }
  if code == -7 { return "invalid argument" }
  if code == -8 { return "the host name resolves to a local address (use the IP address or localhost)" }
  if code == -9 { return "cannot listen on that address (in use or not available)" }
  return "connection failed"
}

// Opens a TCP connection to host:port, waiting at most timeout_ms milliseconds.
// The program may only connect to host:port pairs the person running it has
// listed in the environment variable INK_ALLOW_NET, if that variable is set
// (without it every connection is allowed).
fn net_connect(host: Str, port: Int, timeout_ms: Int) -> NetConn! uses net {
  if len(host) == 0 || len(host) > 255 || port < 1 || port > 65535 || timeout_ms < 1 { return err("net_connect: invalid argument") }
  for i in 0..len(host) { __mem8(48 + i, host[i]) }
  let id = __net_connect(48, len(host), port, timeout_ms)
  if id < 0 { return err("net_connect: " + __net_error(id)) }
  return ok(NetConn(id: id))
}

// Sends all bytes of data within timeout_ms milliseconds in total.
// Returns the number of bytes sent.
fn net_send(c: NetConn, data: Str, timeout_ms: Int) -> Int! uses net {
  if timeout_ms < 1 { return err("net_send: invalid argument") }
  var left = timeout_ms
  var sent = 0
  while sent < len(data) {
    let n = min(len(data) - sent, 32768)
    for i in 0..n { __mem8(4096 + i, data[sent + i]) }
    var off = 0
    while off < n {
      let part = __net_send(c.id, 4096 + off, n - off, left)
      left -= __load64(16)
      if part <= 0 {
        var done = ""
        if sent + off > 0 { done = " after " + Str(sent + off) + " bytes" }
        return err("net_send: " + __net_error(part) + done)
      }
      off += part
      if left <= 0 && sent + off < len(data) { return err("net_send: timed out after " + Str(sent + off) + " bytes") }
    }
    sent += n
  }
  return ok(sent)
}

// The address of the other side of a connection: "127.0.0.1:50123", "[::1]:50123".
fn net_peer(c: NetConn) -> Str! uses net {
  let n = __net_peer(c.id, 4096)
  if n < 0 { return err("net_peer: " + __net_error(n)) }
  let s = __str_new(n)
  for i in 0..n { __str_set(s, i, __load8(4096 + i)) }
  return ok(s)
}

// Sends as many of the first bytes of data as the connection takes right now,
// without waiting. Returns how many (0 when the other side is not reading
// fast enough: keep the rest and try again after the next net_wait).
fn net_send_some(c: NetConn, data: Str) -> Int! uses net {
  let n = min(len(data), 32768)
  if n == 0 { return ok(0) }
  for i in 0..n { __mem8(4096 + i, data[i]) }
  let part = __net_send(c.id, 4096, n, 0)
  if part < 0 { return err("net_send_some: " + __net_error(part)) }
  return ok(part)
}

// Receives up to max bytes (at most 32768 at a time), waiting at most
// timeout_ms milliseconds for data. An empty string means the other side
// closed the connection.
fn net_recv(c: NetConn, max: Int, timeout_ms: Int) -> Str! uses net {
  if max < 1 || timeout_ms < 1 { return err("net_recv: invalid argument") }
  let got = __net_recv(c.id, 4096, min(max, 32768), timeout_ms)
  if got < 0 { return err("net_recv: " + __net_error(got)) }
  let s = __str_new(got)
  for i in 0..got { __str_set(s, i, __load8(4096 + i)) }
  return ok(s)
}

// Reads lines from a connection: see net_lines.
struct NetLines { conn: NetConn, pending: Str, ended: Bool }

// A reader of lines for a connection (keeps what arrived after the last line).
fn net_lines(c: NetConn) -> NetLines { return NetLines(conn: c, pending: "", ended: false) }

// The next line without its line end ("\n" or "\r\n"). none when the other side
// has closed the connection and no line is left (a last line without a line end
// is still given). An error if no complete line arrives within timeout_ms.
fn net_read_line(r: NetLines, timeout_ms: Int) -> Str?! uses net {
  // one limit for the whole line: bytes that keep arriving do not extend it
  let start = __net_now()
  while true {
    let at = find(r.pending, "\n", 0)
    if at >= 0 {
      var line = substr(r.pending, 0, at)
      r.pending = substr(r.pending, at + 1, len(r.pending))
      if ends_with(line, "\r") { line = substr(line, 0, len(line) - 1) }
      return ok(some(line))
    }
    if r.ended {
      if len(r.pending) == 0 { return ok(none) }
      let last = r.pending
      r.pending = ""
      return ok(some(last))
    }
    var left = timeout_ms
    if start >= 0 { left = timeout_ms - (__net_now() - start) }
    if left < 1 { return err("net_recv: timed out") }
    let got = try net_recv(r.conn, 32768, left)
    if len(got) == 0 {
      r.ended = true
    } else {
      r.pending = r.pending + got
    }
  }
  return ok(none)
}

// Closes the connection. Closing twice is harmless.
fn net_close(c: NetConn) uses net {
  let _ = __net_close(c.id)
}

// A listening TCP socket (see net_listen). Its field is internal.
struct NetListener { id: Int }

// Listens for TCP connections on an IP address and port. The program may only
// listen on address:port pairs the person running it has listed in the
// environment variable INK_ALLOW_LISTEN (any, if it is not set); port 0 lets the
// system choose a free port (it must be listed as "address:0").
fn net_listen(addr: Str, port: Int) -> NetListener! uses net {
  if len(addr) == 0 || len(addr) > 255 || port < 0 || port > 65535 { return err("net_listen: invalid argument") }
  for i in 0..len(addr) { __mem8(48 + i, addr[i]) }
  let id = __net_listen(48, len(addr), port)
  if id == -1 { return err("net_listen: not allowed (the address:port is not listed in INK_ALLOW_LISTEN)") }
  if id == -7 { return err("net_listen: invalid argument (the address must be an IP address)") }
  if id < 0 { return err("net_listen: " + __net_error(id)) }
  return ok(NetListener(id: id))
}

// The port the listener uses (useful after listening on port 0).
fn net_listener_port(l: NetListener) -> Int! uses net {
  let p = __net_port(l.id)
  if p < 0 { return err("net_listener_port: " + __net_error(p)) }
  return ok(p)
}

// Waits at most timeout_ms milliseconds for the next incoming connection.
fn net_accept(l: NetListener, timeout_ms: Int) -> NetConn! uses net {
  if timeout_ms < 1 { return err("net_accept: invalid argument") }
  let id = __net_accept(l.id, timeout_ms)
  if id < 0 { return err("net_accept: " + __net_error(id)) }
  return ok(NetConn(id: id))
}

// Stops listening. Closing twice is harmless; accepted connections stay open.
fn net_close_listener(l: NetListener) uses net {
  let _ = __net_unlisten(l.id)
}

fn __net_put_id(at: Int, id: Int) {
  for b in 0..8 { __mem8(at + b, (id >> (b * 8)) & 255) }
}

// Waits at most timeout_ms milliseconds until one of the connections can be
// read (data arrived or the other side closed) or one of the listeners has a
// waiting client, so that one program can serve many clients. Returns the
// indexes that are ready: i for conns[i], len(conns) + j for listeners[j];
// an empty list when the time ran out. At most 258 entries in total.
fn net_wait(conns: [NetConn], listeners: [NetListener], timeout_ms: Int) -> [Int]! uses net {
  let n = len(conns) + len(listeners)
  if n > 258 || timeout_ms < 1 { return err("net_wait: invalid argument") }
  for i in 0..len(conns) { __net_put_id(4096 + i * 8, conns[i].id) }
  for j in 0..len(listeners) { __net_put_id(4096 + (len(conns) + j) * 8, listeners[j].id) }
  let got = __net_poll(4096, n, timeout_ms)
  if got < 0 { return err("net_wait: " + __net_error(got)) }
  let ready: [Int] = []
  for i in 0..n {
    if __load8(4096 + n * 8 + i) == 1 { push(ready, i) }
  }
  return ok(ready)
}

// A random number generator with a seed: the same seed gives the same numbers,
// on every back end (for tests, simulations, shuffles). Not for secrets: use random_int.
struct Rng { state: Int }

fn rng_new(seed: Int) -> Rng { return Rng(state: seed) }

// The next 64 random bits (splitmix64).
fn rng_next(r: Rng) -> Int {
  r.state = r.state +% -7046029254386353131
  var z = r.state
  z = (z ^ ((z >> 30) & 17179869183)) *% -4658895280553007687
  z = (z ^ ((z >> 27) & 137438953471)) *% -7723592293110705685
  return z ^ ((z >> 31) & 8589934591)
}

// A number from 0 up to n - 1 (n >= 1).
fn rng_below(r: Rng, n: Int) -> Int {
  if n < 1 { panic("rng_below: n must be at least 1") }
  return (rng_next(r) & 9223372036854775807) % n
}

// A Float from 0.0 up to, not including, 1.0.
fn rng_float(r: Rng) -> Float { return Float((rng_next(r) >> 11) & 9007199254740991) / 9007199254740992.0 }

// Puts the elements of xs in a random order.
fn rng_shuffle<T>(r: Rng, xs: [T]) {
  var i = len(xs) - 1
  while i > 0 {
    swap(xs, i, rng_below(r, i + 1))
    i -= 1
  }
}

// 64 uniformly random bits from the host's secure random source.
fn random_int() -> Int uses rand {
  if __random(16, 8) != 0 { panic("random_int: no random source available") }
  return __load64(16)
}

fn __fs_error(code: Int) -> Str {
  if code == 44 { return "no such file" }
  if code == 2 { return "permission denied" }
  if code == 31 { return "it is a directory" }
  if code == 76 { return "the path leaves the directory the program may use" }
  if code == 28 { return "invalid path" }
  if code == 20 { return "it exists already" }
  if code == 55 { return "the directory is not empty" }
  if code == 54 { return "it is not a directory" }
  if code == 33 { return "too many open files" }
  return "the system refused (code " + Str(code) + ")"
}

// Removes a file (not a directory). Native programs only.
fn remove_file(path: Str) -> Bool! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("remove_file: invalid path") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __file_remove(48, n)
  if e == -8 { return err("remove_file: not available here (WebAssembly and JavaScript hosts)") }
  if e != 0 { return err("remove_file: cannot remove '" + path + "': " + __fs_error(e)) }
  return ok(true)
}

// Makes a directory (its parent must exist). Native programs only.
fn make_dir(path: Str) -> Bool! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("make_dir: invalid path") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __file_op(3, 48, n, 0, 0)
  if e == -8 { return err("make_dir: not available here (WebAssembly and JavaScript hosts)") }
  if e == -44 { return err("make_dir: cannot make '" + path + "': the directory above it does not exist") }
  if e < 0 { return err("make_dir: cannot make '" + path + "': " + __fs_error(0 - e)) }
  return ok(true)
}

// Removes an empty directory. Native programs only.
fn remove_dir(path: Str) -> Bool! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("remove_dir: invalid path") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __file_op(4, 48, n, 0, 0)
  if e == -8 { return err("remove_dir: not available here (WebAssembly and JavaScript hosts)") }
  if e == -44 { return err("remove_dir: cannot remove '" + path + "': no such directory") }
  if e < 0 { return err("remove_dir: cannot remove '" + path + "': " + __fs_error(0 - e)) }
  return ok(true)
}

// The size of a file in bytes, without reading it. Native programs only.
fn file_size(path: Str) -> Int! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("file_size: invalid path") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __file_op(1, 48, n, 0, 0)
  if e == -8 { return err("file_size: not available here (WebAssembly and JavaScript hosts)") }
  if e < 0 { return err("file_size: cannot open '" + path + "': " + __fs_error(0 - e)) }
  return ok(e)
}

// Gives the file `from` the name `to`, replacing a file that is there (in one
// step: a reader sees the old file or the new one). Native programs only.
fn rename_file(from: Str, to: Str) -> Bool! uses fs {
  let n = len(from)
  let m = len(to)
  if n == 0 || n > 960 || m == 0 || m > 960 { return err("rename_file: invalid path") }
  for i in 0..n { __mem8(48 + i, from[i]) }
  for i in 0..m { __mem8(4096 + i, to[i]) }
  let e = __file_op(2, 48, n, 4096, m)
  if e == -8 { return err("rename_file: not available here (WebAssembly and JavaScript hosts)") }
  if e < 0 { return err("rename_file: cannot rename '" + from + "' to '" + to + "': " + __fs_error(0 - e)) }
  return ok(true)
}

// The names in a directory, sorted; the name of a directory ends in "/".
// Paths follow the rules of read_file. Native programs only.
fn list_dir(path: Str) -> [Str]! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("list_dir: invalid path") }
  let out: [Str] = []
  var index = 0
  while true {
    for i in 0..n { __mem8(48 + i, path[i]) }
    let got = __dir_entry(48, n, index, 4096)
    if got == -1 { break }
    if got < 0 {
      if got == -8 { return err("list_dir: not available here (WebAssembly and JavaScript hosts)") }
      if got == -44 { return err("list_dir: cannot list '" + path + "': no such directory") }
      return err("list_dir: cannot list '" + path + "': " + __fs_error(0 - got))
    }
    let s = __str_new(got)
    for k in 0..got { __str_set(s, k, __load8(4096 + k)) }
    push(out, s)
    index += 1
  }
  __sort_strs(out)
  return ok(out)
}

// Reads a whole file. Paths are relative to the directory granted by the host.
fn read_file(path: Str) -> Str! uses fs {
  let n = len(path)
  if n > 960 { return err("read_file: path too long") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __path_open(48, n, 0, 2)
  if e != 0 { return err("read_file: cannot open '" + path + "': " + __fs_error(e)) }
  let fd = __load32(12)
  let parts: [Str] = []
  while true {
    __mem32(0, 4096)
    __mem32(4, 32768)
    let re = __ffd_read(fd, 0, 1, 8)
    let got = __load32(8)
    if re != 0 {
      let _ = __fd_close(fd)
      return err("read_file: read failed for '" + path + "'")
    }
    if got == 0 { break }
    let s = __str_new(got)
    for k in 0..got { __str_set(s, k, __load8(4096 + k)) }
    push(parts, s)
  }
  let _ = __fd_close(fd)
  return ok(join(parts, ""))
}

// Puts the values into the places of a template, in order. A place is `{}`,
// `{:>8}` (at least 8 wide, text at the right) or `{:<8}` (text at the left);
// `{{` and `}}` give a brace. Panics if places and values do not match in number.
fn format(template: Str, values: [Str]) -> Str {
  let parts: [Str] = []
  let n = len(template)
  var i = 0
  var start = 0
  var used = 0
  while i < n {
    let c = template[i]
    if (c == '{' || c == '}') && i + 1 < n && template[i + 1] == c {
      push(parts, substr(template, start, i + 1))
      i += 2
      start = i
    } else if c == '{' {
      let close = find(template, "}", i)
      if close < 0 { panic("format: `{` without `}` in \"" + template + "\"") }
      push(parts, substr(template, start, i))
      if used >= len(values) { panic("format: more places than values in \"" + template + "\"") }
      var text = values[used]
      used += 1
      let spec = substr(template, i + 1, close)
      if len(spec) > 0 {
        var width = -1
        if len(spec) > 2 && spec[0] == ':' && (spec[1] == '>' || spec[1] == '<') { width = parse_int(substr(spec, 2, len(spec))) ?? -1 }
        if width < 0 { panic("format: unknown place `{" + spec + "}` (use {}, {:>8} or {:<8})") }
        if spec[1] == '>' { text = pad_left(text, width, ' ') } else { text = pad_right(text, width, ' ') }
      }
      push(parts, text)
      i = close + 1
      start = i
    } else {
      i += 1
    }
  }
  if used != len(values) { panic("format: more values than places in \"" + template + "\"") }
  push(parts, substr(template, start, n))
  return join(parts, "")
}

// Joins two parts of a path with one "/" between them.
fn path_join(a: Str, b: Str) -> Str {
  if len(a) == 0 { return b }
  if len(b) == 0 { return a }
  if ends_with(a, "/") { return a + b }
  return a + "/" + b
}

// Every file below a directory, as paths that start with `path` (sorted within
// each directory, a directory's files after its own). Native programs only.
fn walk_dir(path: Str) -> [Str]! uses fs {
  let out: [Str] = []
  let dirs: [Str] = []
  for name in try list_dir(path) {
    if ends_with(name, "/") {
      push(dirs, substr(name, 0, len(name) - 1))
    } else {
      push(out, path_join(path, name))
    }
  }
  for d in dirs {
    for f in try walk_dir(path_join(path, d)) { push(out, f) }
  }
  return ok(out)
}

// Whether path names a directory that can be listed. Native programs only (false elsewhere).
fn dir_exists(path: Str) -> Bool uses fs { return is_ok(list_dir(path)) }

// Removes a directory with everything in it. Stops at the first thing that cannot be removed.
fn remove_tree(path: Str) -> Bool! uses fs {
  for name in try list_dir(path) {
    if ends_with(name, "/") {
      try remove_tree(path + "/" + substr(name, 0, len(name) - 1))
    } else {
      try remove_file(path + "/" + name)
    }
  }
  return remove_dir(path)
}

// Whether a file (not a directory) with this path exists and can be read.
fn file_exists(path: Str) -> Bool uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return false }
  for i in 0..n { __mem8(48 + i, path[i]) }
  if __path_open(48, n, 0, 2) != 0 { return false }
  let _ = __fd_close(__load32(12))
  return true
}

fn __write_to(path: Str, data: Str, oflags: Int, who: Str) -> Bool! uses fs {
  let n = len(path)
  if n > 960 { return err(who + ": path too long") }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __path_open(48, n, oflags, 64)
  if e != 0 { return err(who + ": cannot open '" + path + "': " + __fs_error(e)) }
  let fd = __load32(12)
  let total = len(data)
  var done = 0
  while done < total {
    let chunk = min(total - done, 32768)
    for k in 0..chunk { __mem8(4096 + k, data[done + k]) }
    var off = 0
    while off < chunk {
      __mem32(0, 4096 + off)
      __mem32(4, chunk - off)
      let we = __ffd_write(fd, 0, 1, 8)
      let w = __load32(8)
      if we != 0 || w == 0 {
        let _ = __fd_close(fd)
        return err(who + ": write failed for '" + path + "'")
      }
      off += w
    }
    done += chunk
  }
  let _ = __fd_close(fd)
  return ok(true)
}

// Creates or replaces a file with the given contents.
fn write_file(path: Str, data: Str) -> Bool! uses fs { return __write_to(path, data, 9, "write_file") }

// Adds data at the end of a file, creating the file if it does not exist.
fn append_file(path: Str, data: Str) -> Bool! uses fs {
  if __append_ok(0) == 1 { return __write_to(path, data, 17, "append_file") }
  // a host without an append mode (WebAssembly, JavaScript): rewrite the file
  var old = ""
  if file_exists(path) { old = try read_file(path) }
  return __write_to(path, old + data, 9, "append_file")
}

// ---- other programs -----------------------------------------------------------

// The bytes of memory the program's values take now: what was alive at the
// last garbage collection plus everything created since. none where the host
// manages memory (WebAssembly, JavaScript).
fn memory_bytes() -> Int? uses env {
  let n = __mem_stat(0)
  if n < 0 { return none }
  return some(n)
}

// The operating system's number for this process. none on WebAssembly and JavaScript hosts.
fn process_id() -> Int? uses env {
  let n = __mem_stat(2)
  if n < 0 { return none }
  return some(n)
}

// The highest value memory_bytes has had since the program started.
fn memory_peak_bytes() -> Int? uses env {
  let n = __mem_stat(1)
  if n < 0 { return none }
  return some(n)
}

// The value of an environment variable, or none if it is not set. WebAssembly
// and JavaScript programs have no environment: there it is always none.
fn env_get(name: Str) -> Str? uses env {
  let n = len(name)
  if n == 0 || n > 200 { return none }
  for i in 0..n { __mem8(48 + i, name[i]) }
  let got = __env_get(48, n, 4096, 32768)
  if got < 0 { return none }
  let s = __str_new(got)
  for k in 0..got { __str_set(s, k, __load8(4096 + k)) }
  return some(s)
}

// What a program run by proc_run left behind: its exit status (0 usually means
// success) and everything it wrote to standard output and standard error.
struct ProcResult { status: Int, out: Str, err: Str }

fn __proc_error(code: Int) -> Str {
  if code == -1 { return "not allowed (the program is not listed in INK_ALLOW_PROC)" }
  if code == -2 { return "cannot start the program (not found, or not an executable)" }
  if code == -4 { return "timed out (the program was stopped)" }
  if code == -6 { return "too many open files" }
  if code == -7 { return "invalid argument" }
  if code == -8 { return "running programs is not available here (WebAssembly and JavaScript hosts)" }
  return "failed"
}

// Writes the program name and its arguments, each followed by a zero byte, at
// address 4096. Returns the size, or -1 if they do not fit or contain a zero byte.
fn __proc_argv(program: Str, args: [Str]) -> Int {
  var at = 0
  var k = -1
  while k < len(args) {
    var s = program
    if k >= 0 { s = args[k] }
    let n = len(s)
    if at + n + 1 > 32768 { return -1 }
    for i in 0..n {
      if s[i] == 0 { return -1 }
      __mem8(4096 + at + i, s[i])
    }
    __mem8(4096 + at + n, 0)
    at += n + 1
    k += 1
  }
  return at
}

// Reads the rest of a file of the runtime and closes it.
fn __proc_read(fd: Int) -> Str? uses proc {
  let parts: [Str] = []
  var failed = false
  while !failed {
    __mem32(0, 4096)
    __mem32(4, 32768)
    let re = __pfd_read(fd, 0, 1, 8)
    let got = __load32(8)
    if re != 0 {
      failed = true
    } else {
      if got == 0 { break }
      let s = __str_new(got)
      for k in 0..got { __str_set(s, k, __load8(4096 + k)) }
      push(parts, s)
    }
  }
  let _ = __pfd_close(fd)
  if failed { return none }
  return some(join(parts, ""))
}

// Runs another program and waits for it to finish, at most timeout_ms
// milliseconds (then it is stopped and the result is an error). `input` is
// what the program reads from standard input. There is no shell: `args` reach
// the program exactly as given, and the program is found the way the system
// finds commands (PATH). Only programs that the person running this program
// listed in the environment variable INK_ALLOW_PROC can be run (any program, if
// that variable is not set).
// Native programs only: elsewhere the result is always an error.
fn proc_run(program: Str, args: [Str], input: Str, timeout_ms: Int) -> ProcResult! uses proc {
  if len(program) == 0 || timeout_ms < 1 { return err("proc_run: invalid argument") }
  let fd = __proc_open(0)
  if fd < 0 { return err("proc_run: " + __proc_error(fd)) }
  let total = len(input)
  var done = 0
  while done < total {
    let chunk = min(total - done, 32768)
    for k in 0..chunk { __mem8(4096 + k, input[done + k]) }
    var off = 0
    while off < chunk {
      __mem32(0, 4096 + off)
      __mem32(4, chunk - off)
      let we = __pfd_write(fd, 0, 1, 8)
      let w = __load32(8)
      if we != 0 || w == 0 {
        let _ = __pfd_close(fd)
        return err("proc_run: cannot store the input")
      }
      off += w
    }
    done += chunk
  }
  let n = __proc_argv(program, args)
  if n < 0 {
    let _ = __pfd_close(fd)
    return err("proc_run: the arguments are too long (32 KiB in total) or contain a zero byte")
  }
  let r = __proc_run(4096, n, fd, timeout_ms)
  if r < 0 { return err("proc_run: '" + program + "': " + __proc_error(r)) }
  let status = __load64(16)
  let out = __proc_read(r % 64)
  let errs = __proc_read(r / 64)
  match out {
    some(o) {
      match errs {
        some(e) { return ok(ProcResult(status: status, out: o, err: e)) }
        none { }
      }
    }
    none { }
  }
  return err("proc_run: cannot read the output of '" + program + "'")
}

// A program started with proc_start. Its fields are internal.
struct Proc { id: Int, program: Str, collected: Bool }

// Starts a program and returns at once, while it keeps running: a server to
// connect to, several commands side by side. `input` is its standard input.
// Collect it with proc_wait or end it with proc_stop; at most 16 run at a time.
// The rules of proc_run apply (arguments, INK_ALLOW_PROC). Native programs only.
fn proc_start(program: Str, args: [Str], input: Str) -> Proc! uses proc {
  if len(program) == 0 { return err("proc_start: invalid argument") }
  let fd = __proc_open(0)
  if fd < 0 { return err("proc_start: " + __proc_error(fd)) }
  let total = len(input)
  var done = 0
  while done < total {
    let chunk = min(total - done, 32768)
    for k in 0..chunk { __mem8(4096 + k, input[done + k]) }
    var off = 0
    while off < chunk {
      __mem32(0, 4096 + off)
      __mem32(4, chunk - off)
      let we = __pfd_write(fd, 0, 1, 8)
      let w = __load32(8)
      if we != 0 || w == 0 {
        let _ = __pfd_close(fd)
        return err("proc_start: cannot store the input")
      }
      off += w
    }
    done += chunk
  }
  let n = __proc_argv(program, args)
  if n < 0 {
    let _ = __pfd_close(fd)
    return err("proc_start: the arguments are too long (32 KiB in total) or contain a zero byte")
  }
  let r = __proc_run(4096, n, fd, -1)
  if r == -6 { return err("proc_start: '" + program + "': too many programs are running (16) or too many files are open") }
  if r < 0 { return err("proc_start: '" + program + "': " + __proc_error(r)) }
  return ok(Proc(id: r, program: program, collected: false))
}

// Waits until one of the started programs has ended and returns its index in ps,
// or -1 if none has ended within timeout_ms (or ps holds none that still counts).
// The program is not collected: call proc_wait on it next.
fn proc_wait_any(ps: [Proc], timeout_ms: Int) -> Int uses proc {
  // waits by waiting on one of the programs for a short while, so no clock is needed
  var waited = 0
  var pause = 1
  while true {
    var live = -1
    for i, p in ps {
      if !p.collected {
        if live < 0 { live = i }
        if __proc_wait(p.id, 0, 1) == 0 { return i }
      }
    }
    if live < 0 || waited >= timeout_ms { return -1 }
    let step = min(pause, max(timeout_ms - waited, 1))
    if __proc_wait(ps[live].id, step, 3) == 0 { return live }
    waited += step
    if pause < 20 { pause *= 2 }
  }
  return -1
}

// Whether a program started with proc_start is still running.
fn proc_running(p: Proc) -> Bool uses proc {
  if p.collected { return false }
  return __proc_wait(p.id, 0, 1) == 1
}

// Waits up to timeout_ms for a program started with proc_start and gives its
// exit status and output, as proc_run does. If it has not ended by then it is
// stopped and the result is an error ("timed out"). A program is collected once.
fn proc_wait(p: Proc, timeout_ms: Int) -> ProcResult! uses proc {
  if p.collected { return err("proc_wait: '" + p.program + "' was collected or stopped before") }
  p.collected = true
  let r = __proc_wait(p.id, timeout_ms, 0)
  if r < 0 { return err("proc_wait: '" + p.program + "': " + __proc_error(r)) }
  let status = __load64(16)
  let out = __proc_read(r % 64)
  let errs = __proc_read(r / 64)
  match out {
    some(o) {
      match errs {
        some(e) { return ok(ProcResult(status: status, out: o, err: e)) }
        none { }
      }
    }
    none { }
  }
  return err("proc_wait: cannot read the output of '" + p.program + "'")
}

// Stops a program started with proc_start (if it still runs) and drops its output.
fn proc_stop(p: Proc) uses proc {
  if !p.collected {
    p.collected = true
    let _ = __proc_wait(p.id, 0, 2)
  }
}

// Like proc_run, but the program shares this program's standard input, output
// and error (what it prints appears directly). Returns its exit status.
fn proc_exec(program: Str, args: [Str], timeout_ms: Int) -> Int! uses proc {
  if len(program) == 0 || timeout_ms < 1 { return err("proc_exec: invalid argument") }
  let n = __proc_argv(program, args)
  if n < 0 { return err("proc_exec: the arguments are too long (32 KiB in total) or contain a zero byte") }
  let r = __proc_run(4096, n, 0, timeout_ms)
  if r < 0 { return err("proc_exec: '" + program + "': " + __proc_error(r)) }
  return ok(__load64(16))
}

// ---- devices --------------------------------------------------------------------

// An open hardware device (see dev_open). Its field is internal.
struct Device { id: Int }

fn __dev_error(code: Int) -> Str {
  if code == -1 { return "not allowed (the device is not listed in INK_ALLOW_DEV)" }
  if code == -2 { return "cannot open the device (no such device, in use, or no permission)" }
  if code == -5 { return "the device is closed" }
  if code == -6 { return "too many open devices" }
  if code == -7 { return "invalid argument" }
  if code == -8 { return "devices are not available here (WebAssembly and JavaScript hosts)" }
  if code == -9 { return "end of input" }
  return "device error"
}

// Opens a hardware device by its system name: a serial port ("COM3",
// "/dev/ttyUSB0") or a device file ("/dev/i2c-1", "/sys/class/leds/led0/brightness").
// Only devices that the person running the program listed in the environment
// variable INK_ALLOW_DEV can be opened (any device, if that variable is not
// set). Native programs only.
fn dev_open(name: Str) -> Device! uses dev {
  let n = len(name)
  if n == 0 || n > 900 { return err("dev_open: invalid argument") }
  for i in 0..n { __mem8(48 + i, name[i]) }
  let id = __dev_open(48, n)
  if id < 0 { return err("dev_open: '" + name + "': " + __dev_error(id)) }
  return ok(Device(id: id))
}

// Sets up a serial port: the given speed in bits per second, 8 data bits, no
// parity, 1 stop bit, no flow control, bytes passed through unchanged.
fn dev_serial(d: Device, baud: Int) -> Bool! uses dev {
  let r = __dev_serial(d.id, baud)
  if r == -7 { return err("dev_serial: not a serial port, or a speed it does not support") }
  if r < 0 { return err("dev_serial: " + __dev_error(r)) }
  return ok(true)
}

// Reads up to max bytes (at most 32768 at a time). Returns as soon as some
// bytes are there; an empty string means nothing arrived within timeout_ms.
fn dev_read(d: Device, max: Int, timeout_ms: Int) -> Str! uses dev {
  if max < 1 || timeout_ms < 1 { return err("dev_read: invalid argument") }
  let got = __dev_read(d.id, 4096, min(max, 32768), timeout_ms)
  if got < 0 { return err("dev_read: " + __dev_error(got)) }
  let s = __str_new(got)
  for i in 0..got { __str_set(s, i, __load8(4096 + i)) }
  return ok(s)
}

// Writes all bytes of data within timeout_ms milliseconds in total. Returns
// the number of bytes written.
fn dev_write(d: Device, data: Str, timeout_ms: Int) -> Int! uses dev {
  if timeout_ms < 1 { return err("dev_write: invalid argument") }
  let total = len(data)
  let start = __dev_ms(0)
  var done = 0
  while done < total {
    let chunk = min(total - done, 32768)
    for k in 0..chunk { __mem8(4096 + k, data[done + k]) }
    let left = timeout_ms - (__dev_ms(0) - start)
    if left < 1 { return err("dev_write: timed out after " + Str(done) + " bytes") }
    let w = __dev_write(d.id, 4096, chunk, left)
    if w < 0 { return err("dev_write: " + __dev_error(w)) }
    if w == 0 { return err("dev_write: timed out after " + Str(done) + " bytes") }
    done += w
  }
  return ok(done)
}

// Closes the device. Closing twice is harmless.
fn dev_close(d: Device) uses dev {
  let _ = __dev_close(d.id)
}

// ---- foreign functions ------------------------------------------------------------

// A loaded shared library (see ffi_open). Its field is internal.
struct Library { id: Int }

fn __ffi_error(code: Int) -> Str {
  if code == -1 { return "not allowed (the library is not listed in INK_ALLOW_FFI)" }
  if code == -2 { return "not found" }
  if code == -5 { return "not an open library" }
  if code == -6 { return "too many libraries" }
  if code == -7 { return "invalid argument" }
  if code == -8 { return "foreign functions are not available here (WebAssembly and JavaScript hosts)" }
  return "failed"
}

// Loads a shared library of the system by name ("kernel32.dll", "libc.so.6",
// "libusb-1.0.so.0"). Only libraries that the person running the program listed
// in the environment variable INK_ALLOW_FFI can be loaded (any library, if that
// variable is not set).
// Native 64-bit programs only.
fn ffi_open(name: Str) -> Library! uses ffi {
  let n = len(name)
  if n == 0 || n > 900 { return err("ffi_open: invalid argument") }
  for i in 0..n { __mem8(48 + i, name[i]) }
  let id = __ffi_open(48, n)
  if id < 0 { return err("ffi_open: '" + name + "': " + __ffi_error(id)) }
  return ok(Library(id: id))
}

// Calls a C function of the library with up to 8 arguments, each an integer or
// an address (from ffi_alloc, or returned by another call). Returns the 64 bits
// of its result: for a function that returns a C `int`, pass it through
// ffi_int32. Floating-point arguments and results are not supported.
// Outside Ink's safety: the arguments must be what the C function expects.
fn ffi_call(lib: Library, function: Str, args: [Int]) -> Int! uses ffi {
  let n = len(function)
  if n == 0 || n > 200 || len(args) > 8 { return err("ffi_call: invalid argument (at most 8 arguments)") }
  for i in 0..n { __mem8(48 + i, function[i]) }
  for i in 0..len(args) {
    __mem32(4096 + 8 * i, args[i] & 4294967295)
    __mem32(4100 + 8 * i, (args[i] >> 32) & 4294967295)
  }
  let r = __ffi_call(lib.id, 48, n, len(args))
  if r < 0 { return err("ffi_call: '" + function + "': " + __ffi_error(r)) }
  return ok(__load64(16))
}

// The low 32 bits of v as a signed number (the result of a C function returning `int`).
fn ffi_int32(v: Int) -> Int {
  let low = v & 4294967295
  if low >= 2147483648 { return low - 4294967296 }
  return low
}

// Allocates size bytes of zeroed memory outside the garbage collector and
// returns its address, to pass to C functions. Free it with ffi_free.
fn ffi_alloc(size: Int) -> Int! uses ffi {
  let addr = __ffi_alloc(size)
  if addr == -8 { return err("ffi_alloc: " + __ffi_error(addr)) }
  if addr == 0 { return err("ffi_alloc: invalid size or out of memory") }
  return ok(addr)
}

// Frees memory from ffi_alloc. The address must not be used afterwards.
fn ffi_free(addr: Int) uses ffi {
  let _ = __ffi_free(addr)
}

// Copies exactly the bytes of data to the address (no zero byte is added: write
// text + "\0" for a C string). The memory there must be large enough.
fn ffi_write(addr: Int, data: Str) uses ffi {
  let total = len(data)
  var done = 0
  while done < total {
    let chunk = min(total - done, 32768)
    for k in 0..chunk { __mem8(4096 + k, data[done + k]) }
    if __ffi_copy(addr + done, 4096, chunk, 0) != 0 { panic("ffi_write: invalid address") }
    done += chunk
  }
}

// The n bytes at the address.
fn ffi_read(addr: Int, n: Int) -> Str uses ffi {
  if n < 0 { panic("ffi_read: negative length") }
  let s = __str_new(n)
  var done = 0
  while done < n {
    let chunk = min(n - done, 32768)
    if __ffi_copy(addr + done, 4096, chunk, 1) != 0 { panic("ffi_read: invalid address") }
    for k in 0..chunk { __str_set(s, done + k, __load8(4096 + k)) }
    done += chunk
  }
  return s
}

// Lends size bytes of zeroed memory to body and frees them when body is done,
// also when body returns an error (so `try` inside body cannot leak it).
fn ffi_with<T>(size: Int, body: fn(Int) -> T! uses ffi) -> T! uses ffi {
  let addr = try ffi_alloc(size)
  let result = body(addr)
  ffi_free(addr)
  return result
}

// The low 32 bits of v as a non-negative number (the result of a C function
// returning `unsigned` or a Windows DWORD).
fn ffi_uint32(v: Int) -> Int { return v & 4294967295 }

// Stores value at the address as a little-endian integer of size 1, 2, 4 or 8 bytes.
fn ffi_put(addr: Int, size: Int, value: Int) uses ffi {
  if size != 1 && size != 2 && size != 4 && size != 8 { panic("ffi_put: size must be 1, 2, 4 or 8") }
  let b: [Int] = []
  for i in 0..size { push(b, (value >> (8 * i)) & 255) }
  ffi_write(addr, from_bytes(b))
}

// Loads the little-endian integer of size 1, 2, 4 or 8 bytes at the address.
// Sizes 1, 2 and 4 give a non-negative number; size 8 gives the 64-bit value.
fn ffi_get(addr: Int, size: Int) -> Int uses ffi {
  if size != 1 && size != 2 && size != 4 && size != 8 { panic("ffi_get: size must be 1, 2, 4 or 8") }
  let b = ffi_read(addr, size)
  var v = 0
  for i in 0..size { v = v | (b[i] << (8 * i)) }
  return v
}

// ---- helpers for a WebAssembly host ------------------------------------------------
// A WebAssembly library (a program with `pub` functions) exports these as
// ink_str_new, ink_str_len, ... so that its host can create and read the
// strings and arrays it exchanges with the `pub` functions.

fn __host_str_new(n: Int) -> Str { return __str_new(n) }
fn __host_str_len(s: Str) -> Int { return len(s) }
fn __host_str_get(s: Str, i: Int) -> Int { return s[i] }
fn __host_str_set(s: Str, i: Int, byte: Int) {
  if i < 0 || i >= len(s) || byte < 0 || byte > 255 { panic("ink_str_set: index or byte out of range") }
  __str_set(s, i, byte)
}

fn __host_ints_new() -> [Int] {
  let a: [Int] = []
  return a
}
fn __host_ints_push(a: [Int], v: Int) { push(a, v) }
fn __host_ints_len(a: [Int]) -> Int { return len(a) }
fn __host_ints_get(a: [Int], i: Int) -> Int { return a[i] }

fn __host_floats_new() -> [Float] {
  let a: [Float] = []
  return a
}
fn __host_floats_push(a: [Float], v: Float) { push(a, v) }
fn __host_floats_len(a: [Float]) -> Int { return len(a) }
fn __host_floats_get(a: [Float], i: Int) -> Float { return a[i] }

fn __host_strs_new() -> [Str] {
  let a: [Str] = []
  return a
}
fn __host_strs_push(a: [Str], v: Str) { push(a, v) }
fn __host_strs_len(a: [Str]) -> Int { return len(a) }
fn __host_strs_get(a: [Str], i: Int) -> Str { return a[i] }

// ---- files opened for reading or writing in pieces ---------------------------------

// An open file (see file_open). Its fields are internal.
struct File { fd: Int, writing: Bool, var chunk: Str, var at: Int, var ended: Bool, var closed: Bool }

// Opens a file. mode is "r" to read, "w" to create or replace it, "x" to create
// it only if it does not exist yet (an error otherwise: one step, so two programs
// cannot both succeed), "a" to add at its end (creating it if needed; native
// programs only). At most 60 files are
// open at a time: close them with file_close.
fn file_open(path: Str, mode: Str) -> File! uses fs {
  let n = len(path)
  if n == 0 || n > 960 { return err("file_open: invalid path") }
  var oflags = 0
  var rights = 2
  if mode == "w" {
    oflags = 9
    rights = 64
  } else if mode == "a" {
    if __append_ok(0) != 1 { return err("file_open: mode \"a\" is not available here (WebAssembly and JavaScript hosts): use append_file") }
    oflags = 17
    rights = 64
  } else if mode == "x" {
    oflags = 5
    rights = 64
  } else if mode != "r" {
    return err("file_open: the mode must be \"r\", \"w\", \"a\" or \"x\"")
  }
  for i in 0..n { __mem8(48 + i, path[i]) }
  let e = __path_open(48, n, oflags, rights)
  if e != 0 { return err("file_open: cannot open '" + path + "': " + __fs_error(e)) }
  return ok(File(fd: __load32(12), writing: mode != "r", chunk: "", at: 0, ended: false, closed: false))
}

// Moves the position of a file opened with "r" to byte `pos` (0 = the start):
// the next read starts there. Native programs only.
fn file_seek(f: File, pos: Int) -> Bool! uses fs {
  if f.closed { return err("file_seek: the file is closed") }
  if f.writing { return err("file_seek: the file is open for writing") }
  if pos < 0 { return err("file_seek: negative position") }
  let e = __file_op(5, f.fd, pos, 0, 0)
  if e == -8 { return err("file_seek: not available here (WebAssembly and JavaScript hosts)") }
  if e < 0 { return err("file_seek: cannot move to byte " + Str(pos)) }
  f.chunk = ""
  f.at = 0
  f.ended = false
  return ok(true)
}

// Reads the next piece of the file into f.chunk; false at the end.
fn __file_fill(f: File) -> Bool uses fs {
  if f.ended || f.closed || f.writing { return false }
  __mem32(0, 4096)
  __mem32(4, 32768)
  let re = __ffd_read(f.fd, 0, 1, 8)
  let got = __load32(8)
  if re != 0 || got == 0 {
    f.ended = true
    f.chunk = ""
    f.at = 0
    return false
  }
  let s = __str_new(got)
  for k in 0..got { __str_set(s, k, __load8(4096 + k)) }
  f.chunk = s
  f.at = 0
  return true
}

// The next up to max bytes of the file (at most 32768 at a time); "" at the end.
fn file_read(f: File, max: Int) -> Str uses fs {
  if max < 1 { return "" }
  if f.at >= len(f.chunk) {
    if !__file_fill(f) { return "" }
  }
  let end = min(len(f.chunk), f.at + max)
  let out = substr(f.chunk, f.at, end)
  f.at = end
  return out
}

// The next line of the file without its line end ("\n" or "\r\n"); none at the end.
fn file_read_line(f: File) -> Str? uses fs {
  let parts: [Str] = []
  var any = false
  while true {
    if f.at >= len(f.chunk) {
      if !__file_fill(f) { break }
    }
    any = true
    let nl = find(f.chunk, "\n", f.at)
    if nl >= 0 {
      push(parts, substr(f.chunk, f.at, nl))
      f.at = nl + 1
      var line = join(parts, "")
      if ends_with(line, "\r") { line = substr(line, 0, len(line) - 1) }
      return some(line)
    }
    push(parts, substr(f.chunk, f.at, len(f.chunk)))
    f.at = len(f.chunk)
  }
  if !any { return none }
  return some(join(parts, ""))
}

// Writes data to a file opened with "w" or "a". The data may wait in a buffer:
// file_flush hands it on, file_sync puts it on the disk, file_close does both.
fn file_write(f: File, data: Str) -> Bool! uses fs {
  if f.closed || !f.writing { return err("file_write: the file is not open for writing") }
  let total = len(data)
  var done = 0
  while done < total {
    let piece = min(total - done, 32768)
    for k in 0..piece { __mem8(4096 + k, data[done + k]) }
    var off = 0
    while off < piece {
      __mem32(0, 4096 + off)
      __mem32(4, piece - off)
      let we = __ffd_write(f.fd, 0, 1, 8)
      let w = __load32(8)
      if we != 0 || w == 0 { return err("file_write: the system refused the write") }
      off += w
    }
    done += piece
  }
  return ok(true)
}

// Hands what was written to the operating system: other programs and read_file
// see it, and it survives this program ending (not a power failure: file_sync).
// file_write keeps data in a buffer until then, or until file_close.
fn file_flush(f: File) -> Bool! uses fs {
  if f.closed || !f.writing { return err("file_flush: the file is not open for writing") }
  let e = __file_op(6, f.fd, 0, 0, 0)
  if e == -8 { return ok(true) } // hosts without a buffer of their own
  if e < 0 { return err("file_flush: the system refused") }
  return ok(true)
}

// Like file_flush, and waits until the system has put the data on the disk, so
// that it survives a power failure. Much slower: use it where that matters
// (after a record of a log, before a rename that replaces a file).
fn file_sync(f: File) -> Bool! uses fs {
  if f.closed || !f.writing { return err("file_sync: the file is not open for writing") }
  let e = __file_op(7, f.fd, 0, 0, 0)
  if e == -8 { return ok(true) }
  if e < 0 { return err("file_sync: the system refused") }
  return ok(true)
}

// Closes the file (what was written is then on disk). Closing twice is harmless.
fn file_close(f: File) uses fs {
  if !f.closed {
    f.closed = true
    // nothing read ahead is given out after the close
    f.chunk = ""
    f.at = 0
    f.ended = true
    let _ = __fd_close(f.fd)
  }
}

// Opens the file, gives it to body and closes it when body is done, also when
// body returns an error (so `try` inside body cannot leave it open).
fn file_with<T>(path: Str, mode: Str, body: fn(File) -> T! uses fs) -> T! uses fs {
  let f = try file_open(path, mode)
  let result = body(f)
  file_close(f)
  return result
}

// ---- Map<V>: ordered map with Str keys --------------------------------------
// A hash table whose buckets are balanced (AVL) trees: an operation usually
// touches one or two entries, and even when crafted keys all land in one
// bucket (hash-flooding) it is O(log n), because that bucket is a balanced
// tree. No random seed is needed, so results never depend on the run.
// map_keys returns the keys in sorted order.

struct __MapNode<V> { key: Str, var value: V, var left: __MapNode<V>?, var right: __MapNode<V>?, var height: Int }
struct Map<V> { var buckets: [__MapNode<V>?], var count: Int }

fn __map_h<V>(n: __MapNode<V>?) -> Int {
  match n {
    some(x) { return x.height }
    none { return 0 }
  }
}

fn __map_fix<V>(n: __MapNode<V>) {
  n.height = 1 + max(__map_h(n.left), __map_h(n.right))
}

fn __map_rot_right<V>(n: __MapNode<V>) -> __MapNode<V> {
  let l = unwrap(n.left)
  n.left = l.right
  l.right = some(n)
  __map_fix(n)
  __map_fix(l)
  return l
}

fn __map_rot_left<V>(n: __MapNode<V>) -> __MapNode<V> {
  let r = unwrap(n.right)
  n.right = r.left
  r.left = some(n)
  __map_fix(n)
  __map_fix(r)
  return r
}

fn __map_balance<V>(n: __MapNode<V>) -> __MapNode<V> {
  __map_fix(n)
  let b = __map_h(n.left) - __map_h(n.right)
  if b > 1 {
    let l = unwrap(n.left)
    if __map_h(l.left) < __map_h(l.right) { n.left = some(__map_rot_left(l)) }
    return __map_rot_right(n)
  }
  if b < -1 {
    let r = unwrap(n.right)
    if __map_h(r.right) < __map_h(r.left) { n.right = some(__map_rot_right(r)) }
    return __map_rot_left(n)
  }
  return n
}

fn __map_insert<V>(m: Map<V>, n: __MapNode<V>?, key: Str, value: V) -> __MapNode<V> {
  match n {
    none {
      m.count += 1
      return __MapNode(key: key, value: value, left: none, right: none, height: 1)
    }
    some(x) {
      let c = compare(key, x.key)
      if c == 0 {
        x.value = value
        return x
      }
      if c < 0 { x.left = some(__map_insert(m, x.left, key, value)) } else { x.right = some(__map_insert(m, x.right, key, value)) }
      return __map_balance(x)
    }
  }
}

fn __map_min<V>(n: __MapNode<V>) -> __MapNode<V> {
  var c = n
  while true {
    match c.left {
      some(l) { c = l }
      none { return c }
    }
  }
}

fn __map_remove_min<V>(n: __MapNode<V>) -> __MapNode<V>? {
  match n.left {
    none { return n.right }
    some(l) {
      n.left = __map_remove_min(l)
      return some(__map_balance(n))
    }
  }
}

fn __map_delete<V>(m: Map<V>, n: __MapNode<V>?, key: Str) -> __MapNode<V>? {
  match n {
    none { return none }
    some(x) {
      let c = compare(key, x.key)
      if c < 0 {
        x.left = __map_delete(m, x.left, key)
      } else if c > 0 {
        x.right = __map_delete(m, x.right, key)
      } else {
        m.count -= 1
        match x.right {
          none { return x.left }
          some(r) {
            match x.left {
              none { return x.right }
              some(_) {
                let s = __map_min(r)
                s.right = __map_remove_min(r)
                s.left = x.left
                return some(__map_balance(s))
              }
            }
          }
        }
      }
      return some(__map_balance(x))
    }
  }
}

fn __map_keys<V>(n: __MapNode<V>?, out: [Str]) {
  match n {
    none { }
    some(x) {
      __map_keys(x.left, out)
      push(out, x.key)
      __map_keys(x.right, out)
    }
  }
}

// The bucket of key. len(m.buckets) is a power of two. The hash stays below
// 2^28 and its products below 2^53, which keeps it cheap on every back end.
fn __map_slot<V>(m: Map<V>, key: Str) -> Int {
  var h = 40389
  for i in 0..len(key) { h = ((h ^ key[i]) * 16777619) % 268435399 }
  return h & (len(m.buckets) - 1)
}

fn __map_nodes<V>(n: __MapNode<V>?, out: [__MapNode<V>]) {
  match n {
    none { }
    some(x) {
      __map_nodes(x.left, out)
      push(out, x)
      __map_nodes(x.right, out)
    }
  }
}

// Four times as many buckets (8 at first), with every entry moved to its new one.
fn __map_grow<V>(m: Map<V>) {
  let nodes: [__MapNode<V>] = []
  for b in m.buckets { __map_nodes(b, nodes) }
  let fresh: [__MapNode<V>?] = []
  for i in 0..max(8, len(m.buckets) * 4) { push(fresh, none) }
  m.buckets = fresh
  let saved = m.count
  for n in nodes {
    let at = __map_slot(m, n.key)
    fresh[at] = some(__map_insert(m, fresh[at], n.key, n.value))
  }
  m.count = saved
}

// Sorts strings byte-wise (merge sort: n log n in every case).
fn __sort_strs(a: [Str]) {
  let n = len(a)
  let tmp: [Str] = []
  for x in a { push(tmp, x) }
  var width = 1
  while width < n {
    var lo = 0
    while lo < n {
      let mid = min(lo + width, n)
      let hi = min(lo + 2 * width, n)
      var i = lo
      var j = mid
      var k = lo
      while i < mid && j < hi {
        if compare(a[j], a[i]) < 0 {
          tmp[k] = a[j]
          j += 1
        } else {
          tmp[k] = a[i]
          i += 1
        }
        k += 1
      }
      while i < mid {
        tmp[k] = a[i]
        i += 1
        k += 1
      }
      while j < hi {
        tmp[k] = a[j]
        j += 1
        k += 1
      }
      lo += 2 * width
    }
    for q in 0..n { a[q] = tmp[q] }
    width = width * 2
  }
}

// A new empty map. The value type comes from the context: let m: Map<Int> = map_new()
fn map_new<V>() -> Map<V> { return Map(buckets: [], count: 0) }

// Inserts or replaces the value for key.
fn map_set<V>(m: Map<V>, key: Str, value: V) {
  if m.count >= len(m.buckets) { __map_grow(m) }
  let b = m.buckets
  let at = __map_slot(m, key)
  b[at] = some(__map_insert(m, b[at], key, value))
}

// The value for key, or none.
fn map_get<V>(m: Map<V>, key: Str) -> V? {
  if len(m.buckets) == 0 { return none }
  var cur = m.buckets[__map_slot(m, key)]
  while true {
    match cur {
      none { return none }
      some(x) {
        let c = compare(key, x.key)
        if c == 0 { return some(x.value) }
        if c < 0 { cur = x.left } else { cur = x.right }
      }
    }
  }
}

fn map_has<V>(m: Map<V>, key: Str) -> Bool {
  if len(m.buckets) == 0 { return false }
  var cur = m.buckets[__map_slot(m, key)]
  while true {
    match cur {
      none { return false }
      some(x) {
        let c = compare(key, x.key)
        if c == 0 { return true }
        if c < 0 { cur = x.left } else { cur = x.right }
      }
    }
  }
}

// Removes key; returns whether it was present.
fn map_remove<V>(m: Map<V>, key: Str) -> Bool {
  if len(m.buckets) == 0 { return false }
  let before = m.count
  let b = m.buckets
  let at = __map_slot(m, key)
  b[at] = __map_delete(m, b[at], key)
  return m.count < before
}

fn map_len<V>(m: Map<V>) -> Int { return m.count }

// All keys in sorted (byte-wise) order.
fn map_keys<V>(m: Map<V>) -> [Str] {
  let out: [Str] = []
  for b in m.buckets { __map_keys(b, out) }
  __sort_strs(out)
  return out
}

// ---- IntMap<V>: map with Int keys ------------------------------------------------
// A hash table with chaining. The bucket is the key reduced modulo the number
// of buckets (a power of two) after mixing its bits; the table grows before
// the entries outnumber the buckets.

struct __IntEntry<V> { key: Int, var value: V }
struct IntMap<V> { var buckets: [[__IntEntry<V>]], var count: Int }

fn __imap_slot<V>(m: IntMap<V>, key: Int) -> Int {
  var h = key ^ (key >> 29)
  h = h ^ (h >> 13)
  return h & (len(m.buckets) - 1)
}

fn __imap_grow<V>(m: IntMap<V>) {
  let old = m.buckets
  let fresh: [[__IntEntry<V>]] = []
  for i in 0..max(8, len(old) * 4) {
    let empty: [__IntEntry<V>] = []
    push(fresh, empty)
  }
  m.buckets = fresh
  for b in old {
    for e in b { push(fresh[__imap_slot(m, e.key)], e) }
  }
}

// A new empty map with Int keys. The value type comes from the context:
// let m: IntMap<Str> = imap_new()
fn imap_new<V>() -> IntMap<V> { return IntMap(buckets: [], count: 0) }

// Inserts or replaces the value for key.
fn imap_set<V>(m: IntMap<V>, key: Int, value: V) {
  if m.count >= len(m.buckets) { __imap_grow(m) }
  let b = m.buckets[__imap_slot(m, key)]
  for e in b {
    if e.key == key {
      e.value = value
      return
    }
  }
  push(b, __IntEntry(key: key, value: value))
  m.count += 1
}

// The value for key, or none.
fn imap_get<V>(m: IntMap<V>, key: Int) -> V? {
  if len(m.buckets) == 0 { return none }
  for e in m.buckets[__imap_slot(m, key)] {
    if e.key == key { return some(e.value) }
  }
  return none
}

fn imap_has<V>(m: IntMap<V>, key: Int) -> Bool {
  if len(m.buckets) == 0 { return false }
  for e in m.buckets[__imap_slot(m, key)] {
    if e.key == key { return true }
  }
  return false
}

// Removes key; returns whether it was present.
fn imap_remove<V>(m: IntMap<V>, key: Int) -> Bool {
  if len(m.buckets) == 0 { return false }
  let b = m.buckets[__imap_slot(m, key)]
  for i in 0..len(b) {
    if b[i].key == key {
      b[i] = b[len(b) - 1]
      let _ = pop(b)
      m.count -= 1
      return true
    }
  }
  return false
}

fn imap_len<V>(m: IntMap<V>) -> Int { return m.count }

// A map literal `{"a": 1, "b": 2}`: the keys with their values (a key written
// twice keeps the later value).
fn __map_of<V>(keys: [Str], values: [V]) -> Map<V> {
  let m: Map<V> = map_new()
  for i in 0..len(keys) { map_set(m, keys[i], values[i]) }
  return m
}

// A map literal with whole-number keys: `{1: "one", 2: "two"}`.
fn __imap_of<V>(keys: [Int], values: [V]) -> IntMap<V> {
  let m: IntMap<V> = imap_new()
  for i in 0..len(keys) { imap_set(m, keys[i], values[i]) }
  return m
}

// All keys in ascending order.
fn imap_keys<V>(m: IntMap<V>) -> [Int] {
  let out: [Int] = []
  for b in m.buckets {
    for e in b { push(out, e.key) }
  }
  sort_ints(out)
  return out
}

// ---- Float math --------------------------------------------------------------
// Written in Ink with only + - * / and sqrt, so every back end (native,
// WebAssembly, JavaScript) returns bit-identical results. The algorithms are
// those of FreeBSD's msun / fdlibm (errors below 1 ulp).

// High (signed) and low 32-bit halves of a Float's bit pattern, and back.
fn __fhi(x: Float) -> Int { return __f64_bits(x) >> 32 }
fn __flo(x: Float) -> Int { return __f64_bits(x) & 4294967295 }
fn __fmake(hi: Int, lo: Int) -> Float { return __f64_from_bits(((hi & 4294967295) << 32) | lo) }
// x with the low 32 bits of its mantissa cleared
fn __fhead(x: Float) -> Float { return __f64_from_bits(__f64_bits(x) & -4294967296) }
// 2^n for -1022 <= n <= 1023
fn __pow2(n: Int) -> Float { return __f64_from_bits((n + 1023) << 52) }

// x * 2^n, rounded once
fn __scalb(x: Float, n: Int) -> Float {
  var y = x
  var k = n
  if k > 1023 {
    y = y * __pow2(1023)
    k -= 1023
    if k > 1023 {
      y = y * __pow2(1023)
      k -= 1023
      if k > 1023 { k = 1023 }
    }
  } else if k < -1022 {
    y = y * __pow2(-969)
    k += 969
    if k < -1022 {
      y = y * __pow2(-969)
      k += 969
      if k < -1022 { k = -1022 }
    }
  }
  return y * __pow2(k)
}

// Absolute value of a Float.
fn fabs(x: Float) -> Float { return __f64_from_bits(__f64_bits(x) & 9223372036854775807) }

// The smaller / larger of two Floats; if one is NaN, the other.
fn fmin(a: Float, b: Float) -> Float {
  if a != a { return b }
  if b != b { return a }
  if a < b { return a }
  if b < a { return b }
  if __f64_bits(a) < 0 { return a }
  return b
}

fn fmax(a: Float, b: Float) -> Float {
  if a != a { return b }
  if b != b { return a }
  if a > b { return a }
  if b > a { return b }
  if __f64_bits(a) < 0 { return b }
  return a
}

// Rounds toward zero.
fn trunc(x: Float) -> Float {
  if x < 0.0 { return ceil(x) }
  return floor(x)
}

// Rounds to the nearest whole number, halves away from zero.
fn round(x: Float) -> Float {
  let t = trunc(x)
  if x - t >= 0.5 { return t + 1.0 }
  if t - x >= 0.5 { return t - 1.0 }
  return t
}

// e^x
fn exp(x: Float) -> Float {
  if x != x { return x }
  if x > 709.782712893383973096 { return 1.0 / 0.0 }
  if x < -745.13321910194110842 { return 0.0 }
  let hx = __fhi(x) & 2147483647
  var hi = 0.0
  var lo = 0.0
  var k = 0
  var r = x
  if hx > 0x3fd62e42 {
    // |x| > 0.5 ln2
    if hx < 0x3ff0a2b2 {
      // |x| < 1.5 ln2
      if x > 0.0 {
        hi = x - 6.93147180369123816490e-01
        lo = 1.90821492927058770002e-10
        k = 1
      } else {
        hi = x + 6.93147180369123816490e-01
        lo = -1.90821492927058770002e-10
        k = -1
      }
    } else {
      var half = 0.5
      if x < 0.0 { half = -0.5 }
      k = Int(1.44269504088896338700e+00 * x + half)
      let t = Float(k)
      hi = x - t * 6.93147180369123816490e-01
      lo = t * 1.90821492927058770002e-10
    }
    r = hi - lo
  } else if hx < 0x3e300000 {
    return 1.0 + x
  }
  let t = r * r
  let c = r - t * (1.66666666666666019037e-01 + t * (-2.77777777770155933842e-03 + t * (6.61375632143793436117e-05 + t * (-1.65339022054652515390e-06 + t * 4.13813679705723846039e-08))))
  if k == 0 { return 1.0 - ((r * c) / (c - 2.0) - r) }
  let y = 1.0 - ((lo - (r * c) / (2.0 - c)) - hi)
  return __scalb(y, k)
}

struct __LogParts { k: Int, f: Float, hfsq: Float, sr: Float }

// x = 2^k * (1 + f) with sqrt(2)/2 < 1 + f < sqrt(2); log(1 + f) = f - hfsq + sr.
// Requires a finite x > 0.
fn __log_parts(x: Float) -> __LogParts {
  var k = 0
  var v = x
  var hx = __fhi(v)
  if hx < 0x00100000 {
    // subnormal: scale up by 2^54
    k -= 54
    v = v * 18014398509481984.0
    hx = __fhi(v)
  }
  hx += 0x3ff00000 - 0x3fe6a09e
  k += (hx >> 20) - 0x3ff
  hx = (hx & 0x000fffff) + 0x3fe6a09e
  v = __fmake(hx, __flo(v))
  let f = v - 1.0
  let hfsq = 0.5 * f * f
  let s = f / (2.0 + f)
  let z = s * s
  let w = z * z
  let t1 = w * (3.999999999940941908e-01 + w * (2.222219843214978396e-01 + w * 1.531383769920937332e-01))
  let t2 = z * (6.666666666666735130e-01 + w * (2.857142874366239149e-01 + w * (1.818357216161805012e-01 + w * 1.479819860511658591e-01)))
  return __LogParts(k: k, f: f, hfsq: hfsq, sr: s * (hfsq + (t2 + t1)))
}

// Result of a logarithm for the arguments that need no computation, or none.
fn __log_special(x: Float) -> Float? {
  if x != x { return some(x) }
  if x < 0.0 { return some(0.0 / 0.0) }
  if x == 0.0 { return some(-1.0 / 0.0) }
  if x > 1.7976931348623157e308 { return some(x) }
  if x == 1.0 { return some(0.0) }
  return none
}

// Natural logarithm. NaN for x < 0, -inf for 0.
fn ln(x: Float) -> Float {
  match __log_special(x) {
    some(v) { return v }
    none { }
  }
  let p = __log_parts(x)
  let dk = Float(p.k)
  return p.sr + dk * 1.90821492927058770002e-10 - p.hfsq + p.f + dk * 6.93147180369123816490e-01
}

// Base-2 logarithm; exact for powers of two.
fn log2(x: Float) -> Float {
  match __log_special(x) {
    some(v) { return v }
    none { }
  }
  let p = __log_parts(x)
  let hi = __fhead(p.f - p.hfsq)
  let lo = (p.f - hi) - p.hfsq + p.sr
  var val_hi = hi * 1.44269504072144627571e+00
  var val_lo = (lo + hi) * 1.67517131648865118353e-10 + lo * 1.44269504072144627571e+00
  let y = Float(p.k)
  let w = y + val_hi
  val_lo += (y - w) + val_hi
  val_hi = w
  return val_lo + val_hi
}

// Base-10 logarithm.
fn log10(x: Float) -> Float {
  match __log_special(x) {
    some(v) { return v }
    none { }
  }
  let p = __log_parts(x)
  let hi = __fhead(p.f - p.hfsq)
  let lo = (p.f - hi) - p.hfsq + p.sr
  var val_hi = hi * 4.34294481878168880939e-01
  let dk = Float(p.k)
  let y = dk * 3.01029995663611771306e-01
  var val_lo = dk * 3.69423907715893078616e-13 + (lo + hi) * 2.50829467116452752298e-11 + lo * 4.34294481878168880939e-01
  let w = y + val_hi
  val_lo += (y - w) + val_hi
  val_hi = w
  return val_lo + val_hi
}

// sin on [-pi/4, pi/4] for x + y (y is the tail of x; exact_x: y is zero)
fn __ksin(x: Float, y: Float, exact_x: Bool) -> Float {
  let z = x * x
  let v = z * x
  let r = 8.33333333332248946124e-03 + z * (-1.98412698298579493134e-04 + z * (2.75573137070700676789e-06 + z * (-2.50507602534068634195e-08 + z * 1.58969099521155010221e-10)))
  if exact_x { return x + v * (-1.66666666666666324348e-01 + z * r) }
  return x - ((z * (0.5 * y - v * r) - y) - v * -1.66666666666666324348e-01)
}

// cos on [-pi/4, pi/4] for x + y
fn __kcos(x: Float, y: Float) -> Float {
  let z = x * x
  let w = z * z
  let r = z * (4.16666666666666019037e-02 + z * (-1.38888888888741095749e-03 + z * 2.48015872894767294178e-05)) + (w * w) * (-2.75573143513906633035e-07 + z * (2.08757232129817482790e-09 + z * -1.13596475577881948265e-11))
  let hz = 0.5 * z
  let w1 = 1.0 - hz
  return w1 + (((1.0 - w1) - hz) + (z * r - x * y))
}

// 2/pi in 24-bit pieces: 2/pi = sum of piece[i] * 2^(-24 * (i + 1))
fn __two_over_pi() -> [Int] {
  return [
    10680707, 7228996, 1387004, 2578385, 16069853, 12639074,
    9804092, 4427841, 16666979, 11263675, 12935607, 2387514,
    4345298, 14681673, 3074569, 13734428, 16653803, 1880361,
    10960616, 8533493, 3062596, 8710556, 7349940, 6258241,
    3772886, 3769171, 3798172, 8675211, 12450088, 3874808,
    9961438, 366607, 15675153, 9132554, 7151469, 3571407,
    2607881, 12013382, 4155038, 6285869, 7677882, 13102053,
    15825725, 473591, 9065106, 15363067, 6271263, 9264392,
    5636912, 4652155, 7056368, 13614112, 10155062, 1944035,
    9527646, 15080200, 6658437, 6231200, 6832269, 16767104,
    5075751, 3212806, 1398474, 7579849, 6349435, 12618859
  ]
}

// x = n * pi/2 + (y0 + y1) with |y0 + y1| <= pi/4; n is exact modulo 4 only.
struct __Rem { n: Int, y0: Float, y1: Float }

// For 2^20 <= ax < inf: multiplies the mantissa by the bits of 2/pi that matter
// (exact integer arithmetic), then converts the fraction to a double-double.
fn __rem_pio2_large(ax: Float) -> __Rem {
  let b = __f64_bits(ax)
  let m = (b & 4503599627370495) | 4503599627370496
  let e = (b >> 52) - 1075
  // ax * 2/pi = m * 2^e * sum(piece[i] * 2^(-24 (i + 1))); pieces whose term is a
  // multiple of 4 do not affect the result
  var first = 0
  if e >= 26 { first = (e - 2) / 24 }
  let pieces = __two_over_pi()
  let count = 10
  let frac_bits = 24 * (first + count) - e
  // p = m * (count pieces), in 24-bit limbs, least significant first
  let ml = [m & 16777215, (m >> 24) & 16777215, m >> 48]
  let p: [Int] = []
  for i in 0..count + 4 { push(p, 0) }
  for t in 0..count {
    let d = pieces[first + count - 1 - t]
    var carry = 0
    for j in 0..3 {
      let v = p[t + j] + d * ml[j] + carry
      p[t + j] = v & 16777215
      carry = v >> 24
    }
    var at = t + 3
    while carry > 0 {
      let v = p[at] + carry
      p[at] = v & 16777215
      carry = v >> 24
      at += 1
    }
  }
  // the two bits above the binary point, then round to nearest
  var n = ((p[frac_bits / 24] >> (frac_bits % 24)) & 1) + 2 * ((p[(frac_bits + 1) / 24] >> ((frac_bits + 1) % 24)) & 1)
  let top = (frac_bits - 1) / 24
  let top_bits = (frac_bits - 1) % 24 + 1
  p[top] = p[top] & ((1 << top_bits) - 1)
  var negative = false
  if ((p[top] >> (top_bits - 1)) & 1) == 1 {
    // fraction >= 1/2: use fraction - 1, stored as its magnitude 1 - fraction
    negative = true
    n += 1
    var carry = 1
    for i in 0..top + 1 {
      var mask = 16777215
      if i == top { mask = (1 << top_bits) - 1 }
      let v = (p[i] ^ mask) + carry
      p[i] = v & mask
      carry = v >> 24
      if i == top { carry = 0 }
    }
  }
  var t = top
  while t > 3 && p[t] == 0 { t -= 1 }
  let hi = Float(p[t] * 16777216 + p[t - 1]) * __pow2(24 * (t - 1) - frac_bits)
  let lo = Float(p[t - 2] * 16777216 + p[t - 3]) * __pow2(24 * (t - 3) - frac_bits)
  // (hi + lo) * pi/2, with the rounding error of the leading product (Dekker)
  let ph = 1.5707963267948966
  let pl = 6.123233995736766e-17
  let prod = hi * ph
  let ca = 134217729.0 * hi
  let a1 = ca - (ca - hi)
  let a2 = hi - a1
  let cb = 134217729.0 * ph
  let b1 = cb - (cb - ph)
  let b2 = ph - b1
  let err = (((a1 * b1 - prod) + a1 * b2 + a2 * b1) + a2 * b2) + (hi * pl + lo * ph)
  let y0 = prod + err
  let y1 = (prod - y0) + err
  if negative { return __Rem(n: n, y0: -y0, y1: -y1) }
  return __Rem(n: n, y0: y0, y1: y1)
}

// Requires a finite x.
fn __rem_pio2(x: Float) -> __Rem {
  let ax = fabs(x)
  let ix = __fhi(ax)
  var n = 0
  var y0 = 0.0
  var y1 = 0.0
  if ix < 0x413921fb {
    // |x| < 2^20 * pi/2: subtract n * pi/2 in up to three steps (Cody and Waite)
    n = Int(ax * 6.36619772367581382433e-01 + 0.5)
    let nf = Float(n)
    var r = ax - nf * 1.57079632673412561417e+00
    var w = nf * 6.07710050650619224932e-11
    let j = ix >> 20
    y0 = r - w
    if j - ((__fhi(y0) >> 20) & 2047) > 16 {
      var t = r
      w = nf * 6.07710050630396597660e-11
      r = t - w
      w = nf * 2.02226624879595063154e-21 - ((t - r) - w)
      y0 = r - w
      if j - ((__fhi(y0) >> 20) & 2047) > 49 {
        t = r
        w = nf * 2.02226624871116645580e-21
        r = t - w
        w = nf * 8.47842766036889956997e-32 - ((t - r) - w)
        y0 = r - w
      }
    }
    y1 = (r - y0) - w
  } else {
    let big = __rem_pio2_large(ax)
    n = big.n
    y0 = big.y0
    y1 = big.y1
  }
  if x < 0.0 { return __Rem(n: 0 - n, y0: -y0, y1: -y1) }
  return __Rem(n: n, y0: y0, y1: y1)
}

// Sine of an angle in radians.
fn sin(x: Float) -> Float {
  let ix = __fhi(x) & 2147483647
  if ix <= 0x3fe921fb {
    if ix < 0x3e500000 { return x }
    return __ksin(x, 0.0, true)
  }
  if ix >= 0x7ff00000 { return x - x }
  let r = __rem_pio2(x)
  let q = r.n & 3
  if q == 0 { return __ksin(r.y0, r.y1, false) }
  if q == 1 { return __kcos(r.y0, r.y1) }
  if q == 2 { return -__ksin(r.y0, r.y1, false) }
  return -__kcos(r.y0, r.y1)
}

// Cosine of an angle in radians.
fn cos(x: Float) -> Float {
  let ix = __fhi(x) & 2147483647
  if ix <= 0x3fe921fb {
    if ix < 0x3e46a09e { return 1.0 }
    return __kcos(x, 0.0)
  }
  if ix >= 0x7ff00000 { return x - x }
  let r = __rem_pio2(x)
  let q = r.n & 3
  if q == 0 { return __kcos(r.y0, r.y1) }
  if q == 1 { return -__ksin(r.y0, r.y1, false) }
  if q == 2 { return -__kcos(r.y0, r.y1) }
  return __ksin(r.y0, r.y1, false)
}

// tan on [-pi/4, pi/4] for x + y; with inverse, -1 / tan instead
fn __ktan(x0: Float, y0: Float, inverse: Bool) -> Float {
  var x = x0
  var y = y0
  let hx = __fhi(x)
  let big = (hx & 2147483647) >= 0x3FE59428
  if big {
    // |x| >= 0.6744: tan(x) = (1 - tan(pi/4 - x)) / (1 + tan(pi/4 - x))
    if hx < 0 {
      x = -x
      y = -y
    }
    x = (7.85398163397448278999e-01 - x) + (3.06161699786838301793e-17 - y)
    y = 0.0
  }
  let z = x * x
  var w = z * z
  var r = 1.33333333333201242699e-01 + w * (2.18694882948595424599e-02 + w * (3.59207910759131235356e-03 + w * (5.88041240820264096874e-04 + w * (7.81794442939557092300e-05 + w * -1.85586374855275456654e-05))))
  var v = z * (5.39682539762260521377e-02 + w * (8.86323982359930005737e-03 + w * (1.45620945432529025516e-03 + w * (2.46463134818469906812e-04 + w * (7.14072491382608190305e-05 + w * 2.59073051863633712884e-05)))))
  var s = z * x
  r = y + z * (s * (r + v) + y)
  r += 3.33333333333334091986e-01 * s
  w = x + r
  if big {
    v = 1.0
    if inverse { v = -1.0 }
    let t = v - 2.0 * (x - (w * w / (w + v) - r))
    if hx < 0 { return -t }
    return t
  }
  if !inverse { return w }
  // -1 / (x + r), accurately
  let zh = __fhead(w)
  v = r - (zh - x)
  let a = -1.0 / w
  let th = __fhead(a)
  s = 1.0 + th * zh
  return th + a * (s + th * v)
}

// Tangent of an angle in radians.
fn tan(x: Float) -> Float {
  let ix = __fhi(x) & 2147483647
  if ix <= 0x3fe921fb {
    if ix < 0x3e400000 { return x }
    return __ktan(x, 0.0, false)
  }
  if ix >= 0x7ff00000 { return x - x }
  let r = __rem_pio2(x)
  return __ktan(r.y0, r.y1, (r.n & 1) == 1)
}

// Arc tangent, in -pi/2..pi/2.
fn atan(x: Float) -> Float {
  if x != x { return x }
  let ix = __fhi(x) & 2147483647
  let neg = x < 0.0
  var v = x
  var id = -1
  if ix >= 0x44100000 {
    // |x| >= 2^66
    if neg { return -1.57079632679489655800e+00 }
    return 1.57079632679489655800e+00
  }
  if ix < 0x3fdc0000 {
    // |x| < 0.4375
    if ix < 0x3e400000 { return x }
  } else {
    v = fabs(x)
    if ix < 0x3ff30000 {
      if ix < 0x3fe60000 {
        id = 0
        v = (2.0 * v - 1.0) / (2.0 + v)
      } else {
        id = 1
        v = (v - 1.0) / (v + 1.0)
      }
    } else if ix < 0x40038000 {
      id = 2
      v = (v - 1.5) / (1.0 + 1.5 * v)
    } else {
      id = 3
      v = -1.0 / v
    }
  }
  let z = v * v
  let w = z * z
  let s1 = z * (3.33333333333329318027e-01 + w * (1.42857142725034663711e-01 + w * (9.09088713343650656196e-02 + w * (6.66107313738753120669e-02 + w * (4.97687799461593236017e-02 + w * 1.62858201153657823623e-02)))))
  let s2 = w * (-1.99999999998764832476e-01 + w * (-1.11111104054623557880e-01 + w * (-7.69187620504482999495e-02 + w * (-5.83357013379057348645e-02 + w * -3.65315727442169155270e-02))))
  if id < 0 { return v - v * (s1 + s2) }
  var hi = 4.63647609000806093515e-01
  var lo = 2.26987774529616870924e-17
  if id == 1 {
    hi = 7.85398163397448278999e-01
    lo = 3.06161699786838301793e-17
  } else if id == 2 {
    hi = 9.82793723247329054082e-01
    lo = 1.39033110312309984516e-17
  } else if id == 3 {
    hi = 1.57079632679489655800e+00
    lo = 6.12323399573676603587e-17
  }
  let r = hi - ((v * (s1 + s2) - lo) - v)
  if neg { return -r }
  return r
}

// Angle of the point (x, y) in radians, in -pi..pi. Note the argument order.
fn atan2(y: Float, x: Float) -> Float {
  if x != x || y != y { return x + y }
  let pi = 3.1415926535897931160e+00
  let pi_lo = 1.2246467991473531772e-16
  let inf = 1.0 / 0.0
  let x_neg = __f64_bits(x) < 0
  let y_neg = __f64_bits(y) < 0
  if x == 1.0 { return atan(y) }
  if y == 0.0 {
    if !x_neg { return y }
    if y_neg { return -pi }
    return pi
  }
  if x == 0.0 {
    if y_neg { return -pi / 2.0 }
    return pi / 2.0
  }
  let ax = fabs(x)
  let ay = fabs(y)
  if ax == inf {
    var r = 0.0
    if ay == inf {
      r = pi / 4.0
      if x_neg { r = 3.0 * pi / 4.0 }
    } else if x_neg {
      r = pi
    }
    if y_neg { return -r }
    return r
  }
  if ay == inf {
    if y_neg { return -pi / 2.0 }
    return pi / 2.0
  }
  // exponent difference decides the shortcuts
  let k = ((__fhi(ay) >> 20) & 2047) - ((__fhi(ax) >> 20) & 2047)
  var z = 0.0
  if k > 60 {
    z = pi / 2.0 + 0.5 * pi_lo
  } else if x_neg && k < -60 {
    z = 0.0
  } else {
    z = atan(fabs(y / x))
  }
  if !x_neg {
    if y_neg { return -z }
    return z
  }
  if y_neg { return (z - pi_lo) - pi }
  return pi - (z - pi_lo)
}

// The rational part shared by asin and acos.
fn __asin_r(z: Float) -> Float {
  let p = z * (1.66666666666666657415e-01 + z * (-3.25565818622400915405e-01 + z * (2.01212532134862925881e-01 + z * (-4.00555345006794114027e-02 + z * (7.91534994289814532176e-04 + z * 3.47933107596021167570e-05)))))
  let q = 1.0 + z * (-2.40339491173441421878e+00 + z * (2.02094576023350569471e+00 + z * (-6.88283971605453293030e-01 + z * 7.70381505559019352791e-02)))
  return p / q
}

// Arc sine, in -pi/2..pi/2. NaN outside -1..1.
fn asin(x: Float) -> Float {
  let pio2_hi = 1.57079632679489655800e+00
  let pio2_lo = 6.12323399573676603587e-17
  let ax = fabs(x)
  if x != x || ax > 1.0 { return 0.0 / 0.0 }
  if ax == 1.0 { return x * pio2_hi + x * pio2_lo }
  if ax < 0.5 {
    if ax < 7.450580596923828e-09 { return x }
    return x + x * __asin_r(x * x)
  }
  let z = (1.0 - ax) * 0.5
  let s = sqrt(z)
  let r = __asin_r(z)
  var t = 0.0
  if ax >= 0.975 {
    t = pio2_hi - (2.0 * (s + s * r) - pio2_lo)
  } else {
    let f = __fhead(s)
    let c = (z - f * f) / (s + f)
    t = 0.5 * pio2_hi - (2.0 * s * r - (pio2_lo - 2.0 * c) - (0.5 * pio2_hi - 2.0 * f))
  }
  if x < 0.0 { return -t }
  return t
}

// Arc cosine, in 0..pi. NaN outside -1..1.
fn acos(x: Float) -> Float {
  let pio2_hi = 1.57079632679489655800e+00
  let pio2_lo = 6.12323399573676603587e-17
  let ax = fabs(x)
  if x != x || ax > 1.0 { return 0.0 / 0.0 }
  if ax == 1.0 {
    if x > 0.0 { return 0.0 }
    return 2.0 * pio2_hi + 2.0 * pio2_lo
  }
  if ax < 0.5 {
    if ax < 1.3877787807814457e-17 { return pio2_hi + pio2_lo }
    return pio2_hi - (x - (pio2_lo - x * __asin_r(x * x)))
  }
  if x < 0.0 {
    let z = (1.0 + x) * 0.5
    let s = sqrt(z)
    let w = __asin_r(z) * s - pio2_lo
    return 2.0 * (pio2_hi - (s + w))
  }
  let z = (1.0 - x) * 0.5
  let s = sqrt(z)
  let df = __fhead(s)
  let c = (z - df * df) / (s + df)
  let w = __asin_r(z) * s + c
  return 2.0 * (df + w)
}

// x raised to the power y. NaN for a negative x with a non-integer y.
fn pow(x: Float, y: Float) -> Float {
  let hx = __fhi(x)
  let lx = __flo(x)
  let hy = __fhi(y)
  let ly = __flo(y)
  var ix = hx & 2147483647
  let iy = hy & 2147483647
  let huge = 1.0e300
  let tiny = 1.0e-300
  if (iy | ly) == 0 { return 1.0 }
  if hx == 0x3ff00000 && lx == 0 { return 1.0 }
  if ix > 0x7ff00000 || (ix == 0x7ff00000 && lx != 0) || iy > 0x7ff00000 || (iy == 0x7ff00000 && ly != 0) { return x + y }
  // for x < 0: 0 = y is not an integer, 1 = odd integer, 2 = even integer
  var yisint = 0
  if hx < 0 {
    if iy >= 0x43400000 {
      yisint = 2
    } else if iy >= 0x3ff00000 {
      let k = (iy >> 20) - 0x3ff
      if k > 20 {
        let j = ly >> (52 - k)
        if (j << (52 - k)) == ly { yisint = 2 - (j & 1) }
      } else if ly == 0 {
        let j = iy >> (20 - k)
        if (j << (20 - k)) == iy { yisint = 2 - (j & 1) }
      }
    }
  }
  if ly == 0 {
    if iy == 0x7ff00000 {
      // y is +-inf
      if ix == 0x3ff00000 && lx == 0 { return 1.0 }
      if ix >= 0x3ff00000 {
        if hy >= 0 { return y }
        return 0.0
      }
      if hy < 0 { return -y }
      return 0.0
    }
    if iy == 0x3ff00000 {
      if hy < 0 { return 1.0 / x }
      return x
    }
    if hy == 0x40000000 { return x * x }
    if hy == 0x3fe00000 && hx >= 0 { return sqrt(x) }
  }
  var ax = fabs(x)
  if lx == 0 && (ix == 0x7ff00000 || ix == 0 || ix == 0x3ff00000) {
    // x is +-0, +-inf or -1
    var z = ax
    if hy < 0 { z = 1.0 / z }
    if hx < 0 {
      if ix == 0x3ff00000 && yisint == 0 {
        z = 0.0 / 0.0
      } else if yisint == 1 {
        z = -z
      }
    }
    return z
  }
  if hx < 0 && yisint == 0 { return 0.0 / 0.0 }
  var sn = 1.0
  if hx < 0 && yisint == 1 { sn = -1.0 }

  var t1 = 0.0
  var t2 = 0.0
  if iy > 0x41e00000 {
    // |y| > 2^31
    if iy > 0x43f00000 {
      if ix <= 0x3fefffff {
        if hy < 0 { return huge * huge }
        return tiny * tiny
      }
      if ix >= 0x3ff00000 {
        if hy > 0 { return huge * huge }
        return tiny * tiny
      }
    }
    if ix < 0x3fefffff {
      if hy < 0 { return sn * huge * huge }
      return sn * tiny * tiny
    }
    if ix > 0x3ff00000 {
      if hy > 0 { return sn * huge * huge }
      return sn * tiny * tiny
    }
    // |1 - x| is tiny: log(x) by x - x^2/2 + x^3/3 - x^4/4
    let t = ax - 1.0
    let w = (t * t) * (0.5 - t * (0.3333333333333333333333 - t * 0.25))
    let u = 1.44269502162933349609e+00 * t
    let v = t * 1.92596299112661746302e-08 - w * 1.44269504088896338700e+00
    t1 = __fhead(u + v)
    t2 = v - (t1 - u)
  } else {
    var n = 0
    if ix < 0x00100000 {
      ax = ax * 9007199254740992.0
      n -= 53
      ix = __fhi(ax)
    }
    n += (ix >> 20) - 0x3ff
    let j = ix & 0x000fffff
    ix = j | 0x3ff00000
    var k = 0
    if j <= 0x3988E {
      k = 0
    } else if j < 0xBB67A {
      k = 1
    } else {
      k = 0
      n += 1
      ix -= 0x00100000
    }
    ax = __fmake(ix, __flo(ax))
    var bp = 1.0
    var dp_h = 0.0
    var dp_l = 0.0
    if k == 1 {
      bp = 1.5
      dp_h = 5.84962487220764160156e-01
      dp_l = 1.35003920212974897128e-08
    }
    // ss = s_h + s_l = (x - 1) / (x + 1) or (x - 1.5) / (x + 1.5)
    var u = ax - bp
    var v = 1.0 / (ax + bp)
    let ss = u * v
    let s_h = __fhead(ss)
    var t_h = __fmake(((ix >> 1) | 0x20000000) + 0x00080000 + (k << 18), 0)
    var t_l = ax - (t_h - bp)
    let s_l = v * ((u - s_h * t_h) - s_h * t_l)
    // log(ax)
    var s2 = ss * ss
    var r = s2 * s2 * (5.99999999999994648725e-01 + s2 * (4.28571428578550184252e-01 + s2 * (3.33333329818377432918e-01 + s2 * (2.72728123808534006489e-01 + s2 * (2.30660745775561754067e-01 + s2 * 2.06975017800338417784e-01)))))
    r += s_l * (s_h + ss)
    s2 = s_h * s_h
    t_h = __fhead(3.0 + s2 + r)
    t_l = r - ((t_h - 3.0) - s2)
    u = s_h * t_h
    v = s_l * t_h + t_l * ss
    // 2 / (3 log 2) * (ss + ...)
    let p_h = __fhead(u + v)
    let p_l = v - (p_h - u)
    let z_h = 9.61796700954437255859e-01 * p_h
    let z_l = -7.02846165095275826516e-09 * p_h + p_l * 9.61796693925975554329e-01 + dp_l
    // log2(ax) = n + dp_h + z_h + z_l
    let t = Float(n)
    t1 = __fhead(((z_h + z_l) + dp_h) + t)
    t2 = z_l - (((t1 - t) - dp_h) - z_h)
  }
  // (y1 + y2) * (t1 + t2)
  let y1 = __fhead(y)
  let p_l = (y - y1) * t1 + y * t2
  var p_h = y1 * t1
  var z = p_l + p_h
  let j = __fhi(z)
  let i = __flo(z)
  if j >= 0x40900000 {
    // z >= 1024
    if ((j - 0x40900000) | i) != 0 { return sn * huge * huge }
    if p_l + 8.0085662595372944372e-17 > z - p_h { return sn * huge * huge }
  } else if (j & 2147483647) >= 0x4090cc00 {
    // z <= -1075
    if j != -1064252416 || i != 0 { return sn * tiny * tiny }
    if p_l <= z - p_h { return sn * tiny * tiny }
  }
  // 2^(p_h + p_l)
  let i2 = j & 2147483647
  var k = (i2 >> 20) - 0x3ff
  var n = 0
  if i2 > 0x3fe00000 {
    // |z| > 0.5: n = round(z)
    n = j + (0x00100000 >> (k + 1))
    k = ((n & 2147483647) >> 20) - 0x3ff
    let t = __fmake(n & (-1 - (0x000fffff >> k)), 0)
    n = ((n & 0x000fffff) | 0x00100000) >> (20 - k)
    if j < 0 { n = 0 - n }
    p_h -= t
  }
  let t = __fhead(p_l + p_h)
  let u = t * 6.93147182464599609375e-01
  let v = (p_l - (t - p_h)) * 6.93147180559945286227e-01 + t * -1.90465429995776804525e-09
  z = u + v
  let w = v - (z - u)
  let tt = z * z
  let tc = z - tt * (1.66666666666666019037e-01 + tt * (-2.77777777770155933842e-03 + tt * (6.61375632143793436117e-05 + tt * (-1.65339022054652515390e-06 + tt * 4.13813679705723846039e-08))))
  let r = (z * tc) / (tc - 2.0) - (w + z * w)
  z = 1.0 - (r - z)
  return sn * __scalb(z, n)
}

// ---- Float from text ---------------------------------------------------------

// a = a * m + add, for 0 <= m <= 2^30 and 0 <= add < 2^30
fn __big_muladd(a: [Int], m: Int, add: Int) {
  var carry = add
  for i in 0..len(a) {
    let t = a[i] * m + carry
    a[i] = t & 1073741823
    carry = t >> 30
  }
  while carry > 0 {
    push(a, carry & 1073741823)
    carry = carry >> 30
  }
}

// a = a / 2
fn __big_shr1(a: [Int]) {
  var carry = 0
  var i = len(a) - 1
  while i >= 0 {
    let t = a[i] + carry * 1073741824
    a[i] = t >> 1
    carry = t & 1
    i -= 1
  }
  while len(a) > 0 && a[len(a) - 1] == 0 { let _ = pop(a) }
}

fn __big_bits(a: [Int]) -> Int {
  if len(a) == 0 { return 0 }
  var top = a[len(a) - 1]
  var n = (len(a) - 1) * 30
  while top > 0 {
    n += 1
    top = top >> 1
  }
  return n
}

// Parses a decimal number: [-]digits[.digits][e[+-]digits] with at least one
// digit before or after the point; also "inf", "-inf" and "nan" (what Str(x)
// prints). The result is the nearest Float (ties to even). Returns none if s
// is anything else.
fn parse_float(s: Str) -> Float? {
  let n = len(s)
  var i = 0
  var neg = false
  if n > 0 && s[0] == 45 {
    neg = true
    i = 1
  }
  if n - i == 3 {
    if s[i] == 105 && s[i + 1] == 110 && s[i + 2] == 102 {
      if neg { return some(-1.0 / 0.0) }
      return some(1.0 / 0.0)
    }
    if !neg && s[0] == 110 && s[1] == 97 && s[2] == 110 { return some(0.0 / 0.0) }
  }
  // mantissa: the first 18 significant digits as an Int, all of them as a big integer
  let digits: [Int] = []
  var small = 0
  var ndigits = 0
  var any = false
  var exp10 = 0
  var seen_point = false
  while i < n {
    let ch = s[i]
    if ch == 46 {
      if seen_point { return none }
      seen_point = true
    } else if ch >= 48 && ch <= 57 {
      any = true
      let d = ch - 48
      if ndigits < 800 {
        if d != 0 || ndigits > 0 {
          __big_muladd(digits, 10, d)
          if ndigits < 18 { small = small * 10 + d }
          ndigits += 1
        }
        if seen_point { exp10 -= 1 }
      } else {
        // digits beyond 800 cannot change the rounding, except as "not zero"
        if d != 0 { digits[0] = digits[0] | 1 }
        if !seen_point { exp10 += 1 }
      }
    } else {
      break
    }
    i += 1
  }
  if !any { return none }
  if i < n {
    if s[i] != 101 && s[i] != 69 { return none }
    i += 1
    var eneg = false
    if i < n && (s[i] == 43 || s[i] == 45) {
      eneg = s[i] == 45
      i += 1
    }
    if i == n { return none }
    var e = 0
    while i < n {
      let d = s[i] - 48
      if d < 0 || d > 9 { return none }
      if e < 100000 { e = e * 10 + d }
      i += 1
    }
    if eneg { exp10 -= e } else { exp10 += e }
  }
  var sign = 0
  if neg { sign = -9223372036854775807 - 1 }
  if len(digits) == 0 { return some(__f64_from_bits(sign)) }
  if ndigits <= 15 && exp10 >= -22 && exp10 <= 22 {
    // both the digits and the power of ten are exact Floats: one rounding
    var p = 1.0
    var k = exp10
    if k < 0 { k = 0 - k }
    for q in 0..k { p = p * 10.0 }
    var v = Float(small)
    if exp10 < 0 { v = v / p } else { v = v * p }
    if neg { return some(-v) }
    return some(v)
  }
  let inf_bits = 9218868437227405312
  if ndigits + exp10 > 310 { return some(__f64_from_bits(sign | inf_bits)) }
  if ndigits + exp10 < -330 { return some(__f64_from_bits(sign)) }

  // value = num / den, exactly
  let num = digits
  let den = __big(1)
  if exp10 >= 0 { __big_mul_pow10(num, exp10) } else { __big_mul_pow10(den, 0 - exp10) }
  // scale so that the integer quotient q has 54 or 55 bits
  let sc = 54 - (__big_bits(num) - __big_bits(den))
  if sc >= 0 { __big_shl(num, sc) } else { __big_shl(den, 0 - sc) }
  __big_shl(den, 56)
  var q = 0
  var bit = 56
  while bit >= 0 {
    if __big_cmp(num, den) >= 0 {
      __big_sub(num, den)
      q = q | (1 << bit)
    }
    __big_shr1(den)
    bit -= 1
  }
  let sticky = len(num) > 0
  var nb = 0
  var t = q
  while t > 0 {
    nb += 1
    t = t >> 1
  }
  // value = q * 2^-sc, in [2^ex, 2^(ex + 1))
  var ex = nb - 1 - sc
  var precision = 53
  if ex < -1022 { precision = 53 - (-1022 - ex) }
  let drop = nb - precision
  var m = 0
  if drop <= nb {
    var low = q
    if drop < 62 {
      m = q >> drop
      low = q & ((1 << drop) - 1)
    }
    let half = 1 << (drop - 1)
    if low > half || (low == half && (sticky || (m & 1) == 1)) { m += 1 }
  }
  if ex < -1022 { return some(__f64_from_bits(sign | m)) }
  if m == 9007199254740992 {
    m = 4503599627370496
    ex += 1
  }
  if ex > 1023 { return some(__f64_from_bits(sign | inf_bits)) }
  return some(__f64_from_bits(sign | ((ex + 1023) << 52) | (m & 4503599627370495)))
}

// ---- sorting and text helpers ---------------------------------------------------

// Sorts xs in place so that less(a, b) holds for neighbours a, b where it can.
// Stable (equal elements keep their order); n log n in every case.
fn sort_by<T>(xs: [T], less: fn(T, T) -> Bool) {
  let n = len(xs)
  let tmp: [T] = []
  for x in xs { push(tmp, x) }
  var width = 1
  while width < n {
    var lo = 0
    while lo < n {
      let mid = min(lo + width, n)
      let hi = min(lo + 2 * width, n)
      var i = lo
      var j = mid
      var k = lo
      while i < mid && j < hi {
        if less(xs[j], xs[i]) {
          tmp[k] = xs[j]
          j += 1
        } else {
          tmp[k] = xs[i]
          i += 1
        }
        k += 1
      }
      while i < mid {
        tmp[k] = xs[i]
        i += 1
        k += 1
      }
      while j < hi {
        tmp[k] = xs[j]
        j += 1
        k += 1
      }
      lo += 2 * width
    }
    for q in 0..n { xs[q] = tmp[q] }
    width = width * 2
  }
}

// For tests: stop with a message that shows both values when they differ.
fn expect_int(got: Int, want: Int, what: Str) {
  if got != want { panic(what + ": expected " + Str(want) + ", got " + Str(got)) }
}

fn expect_str(got: Str, want: Str, what: Str) {
  if got != want { panic(what + ": expected \"" + want + "\", got \"" + got + "\"") }
}

fn expect_bool(got: Bool, want: Bool, what: Str) {
  if got != want { panic(what + ": expected " + Str(want) + ", got " + Str(got)) }
}

// Floats are equal here if they differ by at most `tolerance`.
fn expect_float(got: Float, want: Float, tolerance: Float, what: Str) {
  if !(fabs(got - want) <= tolerance) { panic(what + ": expected " + Str(want) + " (within " + Str(tolerance) + "), got " + Str(got)) }
}

// `try x` in main: the value, or "error: <text>" on standard error and exit status 1.
fn __main_try<T>(r: T!) -> T uses io, env {
  match r {
    ok(v) { return v }
    err(e) {
      eprint("error: " + e)
      exit(1)
    }
  }
}

// `result ?? default`: the result as an optional (an error becomes none).
fn __res_opt<T>(r: T!) -> T? {
  match r {
    ok(v) { return some(v) }
    err(_) { return none }
  }
}

// The value of a result, or `fallback` if it is an error.
fn unwrap_or<T>(r: T!, fallback: T) -> T {
  match r {
    ok(v) { return v }
    err(_) { return fallback }
  }
}

// Whether a result holds a value / an error.
fn is_ok<T>(x: T!) -> Bool {
  match x {
    ok(_) { return true }
    err(_) { return false }
  }
}

fn is_err<T>(x: T!) -> Bool {
  match x {
    ok(_) { return false }
    err(_) { return true }
  }
}

// Whether an optional holds a value / is none.
fn is_some<T>(x: T?) -> Bool {
  match x {
    some(_) { return true }
    none { return false }
  }
}

fn is_none<T>(x: T?) -> Bool {
  match x {
    some(_) { return false }
    none { return true }
  }
}

// Exchanges xs[i] and xs[j].
fn swap<T>(xs: [T], i: Int, j: Int) {
  let t = xs[i]
  xs[i] = xs[j]
  xs[j] = t
}

// A new array with f applied to every element.
fn map<T, U>(xs: [T], f: fn(T) -> U) -> [U] {
  let out: [U] = []
  for x in xs { push(out, f(x)) }
  return out
}

// A new array with the elements for which keep returns true.
fn filter<T>(xs: [T], keep: fn(T) -> Bool) -> [T] {
  let out: [T] = []
  for x in xs {
    if keep(x) { push(out, x) }
  }
  return out
}

// Combines the elements from left to right: f(...f(f(start, xs[0]), xs[1])..., xs[n-1]).
fn fold<T, A>(xs: [T], start: A, f: fn(A, T) -> A) -> A {
  var acc = start
  for x in xs { acc = f(acc, x) }
  return acc
}

// Sorts numbers in place, smallest first.
// A sorted copy: xs itself is not changed.
fn sorted_by<T>(xs: [T], less: fn(T, T) -> Bool) -> [T] {
  let out = slice(xs, 0, len(xs))
  sort_by(out, less)
  return out
}

fn sort_ints(xs: [Int]) { sort_by(xs, fn(a: Int, b: Int) -> Bool { return a < b }) }

// Sorts strings in place, byte-wise (the order of compare).
fn sort_strs(xs: [Str]) { __sort_strs(xs) }

// s with the ASCII letters A-Z turned into a-z (other bytes unchanged).
fn to_lower(s: Str) -> Str {
  let out = __str_new(len(s))
  for i in 0..len(s) {
    var c = s[i]
    if c >= 65 && c <= 90 { c += 32 }
    __str_set(out, i, c)
  }
  return out
}

// s with the ASCII letters a-z turned into A-Z (other bytes unchanged).
fn to_upper(s: Str) -> Str {
  let out = __str_new(len(s))
  for i in 0..len(s) {
    var c = s[i]
    if c >= 97 && c <= 122 { c -= 32 }
    __str_set(out, i, c)
  }
  return out
}

// The one-byte string for a byte value 0..255 (panics outside that range).
fn chr(c: Int) -> Str {
  if c < 0 || c > 255 { panic("chr: byte out of range") }
  let out = __str_new(1)
  __str_set(out, 0, c)
  return out
}

// s repeated n times.
fn repeat_str(s: Str, n: Int) -> Str {
  if n <= 0 || len(s) == 0 { return "" }
  let out = __str_new(len(s) * n)
  for i in 0..n { __str_copy(out, i * len(s), s, 0, len(s)) }
  return out
}

// s with fill bytes added on the right until it is width bytes long.
fn pad_right(s: Str, width: Int, fill: Int) -> Str {
  if len(s) >= width { return s }
  return s + repeat_str(chr(fill), width - len(s))
}

// s without leading spaces, tabs and newlines.
fn trim_left(s: Str) -> Str {
  var i = 0
  while i < len(s) && (s[i] == 32 || s[i] == 9 || s[i] == 10 || s[i] == 13) { i += 1 }
  return substr(s, i, len(s))
}

// s without trailing spaces, tabs and newlines.
fn trim_right(s: Str) -> Str {
  var n = len(s)
  while n > 0 && (s[n - 1] == 32 || s[n - 1] == 9 || s[n - 1] == 10 || s[n - 1] == 13) { n -= 1 }
  return substr(s, 0, n)
}

// The number of characters (Unicode code points) of UTF-8 text; len(s) is its number of bytes.
fn char_count(s: Str) -> Int {
  var n = 0
  for i in 0..len(s) {
    if (s[i] & 192) != 128 { n += 1 }
  }
  return n
}

// Whether needle occurs in s.
fn contains(s: Str, needle: Str) -> Bool { return find(s, needle, 0) >= 0 }

// s with every occurrence of `from` replaced by `to` (`from` must not be empty).
fn replace(s: Str, from: Str, to: Str) -> Str {
  if len(from) == 0 { panic("replace: the text to replace is empty") }
  return join(split(s, from), to)
}

// Puts v into xs at index i (0 = the front, len(xs) = the end); the later
// elements move up. Panics if i is out of range.
fn insert_at<T>(xs: [T], i: Int, v: T) {
  if i < 0 || i > len(xs) { panic("insert_at: index out of range") }
  push(xs, v)
  var j = len(xs) - 1
  while j > i {
    xs[j] = xs[j - 1]
    j -= 1
  }
  xs[i] = v
}

// Takes the element at index i out of xs (the later ones move down) and returns it; panics if out of range.
fn remove_at<T>(xs: [T], i: Int) -> T {
  if i < 0 || i >= len(xs) { panic("remove_at: index out of range") }
  let v = xs[i]
  for j in i..len(xs) - 1 { xs[j] = xs[j + 1] }
  let _ = pop(xs)
  return v
}

// A new array with the elements in the opposite order.
fn reverse<T>(xs: [T]) -> [T] {
  let out: [T] = []
  var i = len(xs) - 1
  while i >= 0 {
    push(out, xs[i])
    i -= 1
  }
  return out
}

// Byte classes (ASCII): c is a byte such as s[i] or 'a'.
fn is_digit(c: Int) -> Bool { return c >= '0' && c <= '9' }

fn is_upper(c: Int) -> Bool { return c >= 'A' && c <= 'Z' }

fn is_lower(c: Int) -> Bool { return c >= 'a' && c <= 'z' }

fn is_alpha(c: Int) -> Bool { return is_upper(c) || is_lower(c) }

fn is_alnum(c: Int) -> Bool { return is_alpha(c) || is_digit(c) }

fn is_space(c: Int) -> Bool { return c == ' ' || (c >= 9 && c <= 13) }

// The largest / smallest element; none for an empty array.
fn max_ints(xs: [Int]) -> Int? {
  if len(xs) == 0 { return none }
  var best = xs[0]
  for x in xs {
    if x > best { best = x }
  }
  return some(best)
}

fn min_ints(xs: [Int]) -> Int? {
  if len(xs) == 0 { return none }
  var best = xs[0]
  for x in xs {
    if x < best { best = x }
  }
  return some(best)
}

fn max_floats(xs: [Float]) -> Float? {
  if len(xs) == 0 { return none }
  var best = xs[0]
  for x in xs {
    if x > best { best = x }
  }
  return some(best)
}

fn min_floats(xs: [Float]) -> Float? {
  if len(xs) == 0 { return none }
  var best = xs[0]
  for x in xs {
    if x < best { best = x }
  }
  return some(best)
}

// Sorts Floats in place, smallest first.
fn sort_floats(xs: [Float]) { sort_by(xs, fn(a: Float, b: Float) -> Bool { return a < b }) }

// The sum of the elements (0 for an empty array).
fn sum_ints(xs: [Int]) -> Int {
  var total = 0
  for x in xs { total += x }
  return total
}

fn sum_floats(xs: [Float]) -> Float {
  var total = 0.0
  for x in xs { total += x }
  return total
}

// The index of the first element equal to v, or -1.
fn find_int(xs: [Int], v: Int) -> Int {
  for i in 0..len(xs) {
    if xs[i] == v { return i }
  }
  return -1
}

fn find_str(xs: [Str], v: Str) -> Int {
  for i in 0..len(xs) {
    if xs[i] == v { return i }
  }
  return -1
}

// A new array: the elements of a followed by those of b.
fn concat<T>(a: [T], b: [T]) -> [T] {
  let out: [T] = []
  for x in a { push(out, x) }
  for x in b { push(out, x) }
  return out
}

// The elements start..end (end exclusive) of xs as a new array; panics if out of range.
fn slice<T>(xs: [T], start: Int, end: Int) -> [T] {
  if start < 0 || end > len(xs) || start > end { panic("slice: range out of bounds") }
  let out: [T] = []
  for i in start..end { push(out, xs[i]) }
  return out
}

// n in hexadecimal, lower case, without a prefix; a negative n as its 64-bit pattern.
fn to_hex(n: Int) -> Str {
  if n == 0 { return "0" }
  let digits: [Int] = []
  var v = n
  var count = 0
  while v != 0 && count < 16 {
    let d = v & 15
    if d < 10 { push(digits, 48 + d) } else { push(digits, 87 + d) }
    v = (v >> 4) & 1152921504606846975
    count += 1
  }
  let out: [Int] = []
  var i = len(digits) - 1
  while i >= 0 {
    push(out, digits[i])
    i -= 1
  }
  return from_bytes(out)
}

// s with fill bytes added on the left until it is width bytes long.
fn pad_left(s: Str, width: Int, fill: Int) -> Str {
  if len(s) >= width { return s }
  return repeat_str(chr(fill), width - len(s)) + s
}

// a = a / d for 0 < d <= 2^30; returns the remainder.
fn __big_divmod(a: [Int], d: Int) -> Int {
  var r = 0
  var i = len(a) - 1
  while i >= 0 {
    let t = r * 1073741824 + a[i]
    a[i] = t / d
    r = t % d
    i -= 1
  }
  while len(a) > 0 && a[len(a) - 1] == 0 { let _ = pop(a) }
  return r
}

// x with exactly `decimals` digits after the point (0..100), rounded from its
// exact value, halves away from zero: fmt_float(3.14159, 2) is "3.14",
// fmt_float(2.5, 0) is "3", fmt_float(-0.001, 2) is "-0.00".
fn fmt_float(x: Float, decimals: Int) -> Str {
  if decimals < 0 || decimals > 100 { panic("fmt_float: decimals must be 0..100") }
  if x != x { return "nan" }
  var sign = ""
  if __f64_bits(x) < 0 { sign = "-" }
  let a = fabs(x)
  if a > 1.7976931348623157e308 { return sign + "inf" }
  // a = m * 2^e exactly
  let bits = __f64_bits(a)
  var m = bits & 4503599627370495
  var e = (bits >> 52) - 1075
  if (bits >> 52) == 0 { e = -1074 } else { m = m | 4503599627370496 }
  // n = round(a * 10^decimals)
  let n = __big(m)
  __big_mul_pow10(n, decimals)
  if e >= 0 {
    __big_shl(n, e)
  } else {
    var up = false
    for k in 0..0 - e {
      up = len(n) > 0 && (n[0] & 1) == 1
      __big_shr1(n)
    }
    if up {
      let one = __big(1)
      let sum = __big_add(n, one)
      while len(n) > 0 { let _ = pop(n) }
      for limb in sum { push(n, limb) }
    }
  }
  // decimal digits, least significant first
  let digits: [Int] = []
  while len(n) > 0 {
    var part = __big_divmod(n, 1000000000)
    for k in 0..9 {
      push(digits, 48 + part % 10)
      part = part / 10
    }
  }
  while len(digits) > decimals + 1 && digits[len(digits) - 1] == 48 { let _ = pop(digits) }
  while len(digits) < decimals + 1 { push(digits, 48) }
  let out: [Int] = []
  var i = len(digits) - 1
  while i >= 0 {
    push(out, digits[i])
    if i == decimals && decimals > 0 { push(out, 46) }
    i -= 1
  }
  return sign + from_bytes(out)
}

// ---- JSON ---------------------------------------------------------------------------

// A JSON value. A number without fraction or exponent that fits an Int is an
// Int (exact), any other number a Num. An object keeps its fields in order.
enum Json {
  Null
  Bool(Bool)
  Int(Int)
  Num(Float)
  Str(Str)
  Arr([Json])
  Obj([JsonField])
}

struct JsonField { key: Str, value: Json }

struct __JsonP { text: Str, var at: Int, var problem: Str }

fn __json_fail(p: __JsonP, msg: Str) -> Json {
  if len(p.problem) == 0 { p.problem = msg + " at byte " + Str(p.at) }
  return Json.Null
}

fn __json_space(p: __JsonP) {
  while p.at < len(p.text) && (p.text[p.at] == 32 || p.text[p.at] == 9 || p.text[p.at] == 10 || p.text[p.at] == 13) { p.at += 1 }
}

fn __json_hex4(p: __JsonP) -> Int {
  if p.at + 4 > len(p.text) { return -1 }
  var v = 0
  for k in 0..4 {
    let c = p.text[p.at + k]
    var d = -1
    if c >= 48 && c <= 57 { d = c - 48 }
    if c >= 97 && c <= 102 { d = c - 87 }
    if c >= 65 && c <= 70 { d = c - 55 }
    if d < 0 { return -1 }
    v = v * 16 + d
  }
  p.at += 4
  return v
}

fn __json_utf8(out: [Int], cp: Int) {
  if cp < 128 {
    push(out, cp)
  } else if cp < 2048 {
    push(out, 192 | (cp >> 6))
    push(out, 128 | (cp & 63))
  } else if cp < 65536 {
    push(out, 224 | (cp >> 12))
    push(out, 128 | ((cp >> 6) & 63))
    push(out, 128 | (cp & 63))
  } else {
    push(out, 240 | (cp >> 18))
    push(out, 128 | ((cp >> 12) & 63))
    push(out, 128 | ((cp >> 6) & 63))
    push(out, 128 | (cp & 63))
  }
}

// The string whose opening quote is at p.at.
fn __json_string(p: __JsonP) -> Str {
  p.at += 1
  let out: [Int] = []
  while true {
    if p.at >= len(p.text) {
      let _ = __json_fail(p, "unterminated string")
      return ""
    }
    let c = p.text[p.at]
    if c == 34 {
      p.at += 1
      return from_bytes(out)
    }
    if c < 32 {
      let _ = __json_fail(p, "control character in a string")
      return ""
    }
    if c != 92 {
      push(out, c)
      p.at += 1
    } else {
      if p.at + 1 >= len(p.text) {
        let _ = __json_fail(p, "unterminated string")
        return ""
      }
      let e = p.text[p.at + 1]
      p.at += 2
      if e == 110 {
        push(out, 10)
      } else if e == 116 {
        push(out, 9)
      } else if e == 114 {
        push(out, 13)
      } else if e == 98 {
        push(out, 8)
      } else if e == 102 {
        push(out, 12)
      } else if e == 34 || e == 92 || e == 47 {
        push(out, e)
      } else if e == 117 {
        var cp = __json_hex4(p)
        if cp >= 55296 && cp <= 56319 && p.at + 1 < len(p.text) && p.text[p.at] == 92 && p.text[p.at + 1] == 117 {
          // a surrogate pair: one character beyond U+FFFF
          p.at += 2
          let low = __json_hex4(p)
          if low >= 56320 && low <= 57343 { cp = 65536 + ((cp - 55296) << 10) + (low - 56320) } else { cp = -1 }
        }
        if cp < 0 || (cp >= 55296 && cp <= 57343) {
          let _ = __json_fail(p, "invalid \\u escape")
          return ""
        }
        __json_utf8(out, cp)
      } else {
        let _ = __json_fail(p, "invalid escape in a string")
        return ""
      }
    }
  }
  return ""
}

fn __json_number(p: __JsonP) -> Json {
  let start = p.at
  var whole = true
  if p.at < len(p.text) && p.text[p.at] == 45 { p.at += 1 }
  let digits = p.at
  while p.at < len(p.text) && p.text[p.at] >= 48 && p.text[p.at] <= 57 { p.at += 1 }
  if p.at == digits || (p.at - digits > 1 && p.text[digits] == 48) { return __json_fail(p, "invalid number") }
  if p.at < len(p.text) && p.text[p.at] == 46 {
    whole = false
    p.at += 1
    let frac = p.at
    while p.at < len(p.text) && p.text[p.at] >= 48 && p.text[p.at] <= 57 { p.at += 1 }
    if p.at == frac { return __json_fail(p, "invalid number") }
  }
  if p.at < len(p.text) && (p.text[p.at] == 101 || p.text[p.at] == 69) {
    whole = false
    p.at += 1
    if p.at < len(p.text) && (p.text[p.at] == 43 || p.text[p.at] == 45) { p.at += 1 }
    let ex = p.at
    while p.at < len(p.text) && p.text[p.at] >= 48 && p.text[p.at] <= 57 { p.at += 1 }
    if p.at == ex { return __json_fail(p, "invalid number") }
  }
  let text = substr(p.text, start, p.at)
  if whole {
    match parse_int(text) {
      some(n) { return Json.Int(n) }
      none { }
    }
  }
  var cleaned = text
  // parse_float has no "+" in the exponent
  if find(cleaned, "+", 0) >= 0 { cleaned = join(split(cleaned, "+"), "") }
  match parse_float(cleaned) {
    some(x) { return Json.Num(x) }
    none { return __json_fail(p, "invalid number") }
  }
}

fn __json_word(p: __JsonP, word: Str, value: Json) -> Json {
  if p.at + len(word) <= len(p.text) && substr(p.text, p.at, p.at + len(word)) == word {
    p.at += len(word)
    return value
  }
  return __json_fail(p, "unexpected text")
}

fn __json_value(p: __JsonP, depth: Int) -> Json {
  if depth > 200 { return __json_fail(p, "nested too deeply") }
  __json_space(p)
  if p.at >= len(p.text) { return __json_fail(p, "unexpected end") }
  let c = p.text[p.at]
  if c == 34 { return Json.Str(__json_string(p)) }
  if c == 123 {
    p.at += 1
    let fields: [JsonField] = []
    __json_space(p)
    if p.at < len(p.text) && p.text[p.at] == 125 {
      p.at += 1
      return Json.Obj(fields)
    }
    while len(p.problem) == 0 {
      __json_space(p)
      if p.at >= len(p.text) || p.text[p.at] != 34 { return __json_fail(p, "expected a field name in quotes") }
      let key = __json_string(p)
      __json_space(p)
      if p.at >= len(p.text) || p.text[p.at] != 58 { return __json_fail(p, "expected ':' after a field name") }
      p.at += 1
      push(fields, JsonField(key: key, value: __json_value(p, depth + 1)))
      __json_space(p)
      if p.at < len(p.text) && p.text[p.at] == 44 {
        p.at += 1
      } else if p.at < len(p.text) && p.text[p.at] == 125 {
        p.at += 1
        return Json.Obj(fields)
      } else {
        return __json_fail(p, "expected ',' or '}' in an object")
      }
    }
    return Json.Null
  }
  if c == 91 {
    p.at += 1
    let items: [Json] = []
    __json_space(p)
    if p.at < len(p.text) && p.text[p.at] == 93 {
      p.at += 1
      return Json.Arr(items)
    }
    while len(p.problem) == 0 {
      push(items, __json_value(p, depth + 1))
      __json_space(p)
      if p.at < len(p.text) && p.text[p.at] == 44 {
        p.at += 1
      } else if p.at < len(p.text) && p.text[p.at] == 93 {
        p.at += 1
        return Json.Arr(items)
      } else {
        return __json_fail(p, "expected ',' or ']' in an array")
      }
    }
    return Json.Null
  }
  if c == 116 { return __json_word(p, "true", Json.Bool(true)) }
  if c == 102 { return __json_word(p, "false", Json.Bool(false)) }
  if c == 110 { return __json_word(p, "null", Json.Null) }
  if c == 45 || (c >= 48 && c <= 57) { return __json_number(p) }
  return __json_fail(p, "unexpected character")
}

// Parses JSON text. The error says what is wrong and at which byte.
fn json_parse(text: Str) -> Json! {
  let p = __JsonP(text: text, at: 0, problem: "")
  let v = __json_value(p, 0)
  __json_space(p)
  if len(p.problem) == 0 && p.at < len(text) { let _ = __json_fail(p, "text after the value") }
  if len(p.problem) > 0 { return err("json_parse: " + p.problem) }
  return ok(v)
}

fn __json_quote(s: Str, out: [Str]) {
  let b: [Int] = [34]
  for i in 0..len(s) {
    let c = s[i]
    if c == 34 || c == 92 {
      push(b, 92)
      push(b, c)
    } else if c == 10 {
      push(b, 92)
      push(b, 110)
    } else if c == 13 {
      push(b, 92)
      push(b, 114)
    } else if c == 9 {
      push(b, 92)
      push(b, 116)
    } else if c < 32 {
      for h in [92, 117, 48, 48] { push(b, h) }
      let hi = c >> 4
      let lo = c & 15
      push(b, 48 + hi)
      if lo < 10 { push(b, 48 + lo) } else { push(b, 87 + lo) }
    } else {
      push(b, c)
    }
  }
  push(b, 34)
  push(out, from_bytes(b))
}

fn __json_write(v: Json, out: [Str], indent: Int, level: Int) {
  var nl = ""
  var inner = ""
  var colon = ":"
  if indent > 0 {
    nl = "\n" + repeat_str(" ", indent * level)
    inner = "\n" + repeat_str(" ", indent * (level + 1))
    colon = ": "
  }
  match v {
    Json.Null { push(out, "null") }
    Json.Bool(b) {
      if b { push(out, "true") } else { push(out, "false") }
    }
    Json.Int(n) { push(out, Str(n)) }
    Json.Num(x) {
      // JSON has no NaN or infinity
      if x != x || x - x != 0.0 { push(out, "null") } else { push(out, Str(x)) }
    }
    Json.Str(s) { __json_quote(s, out) }
    Json.Arr(items) {
      if len(items) == 0 {
        push(out, "[]")
      } else {
        push(out, "[")
        for i in 0..len(items) {
          if i > 0 { push(out, ",") }
          push(out, inner)
          __json_write(items[i], out, indent, level + 1)
        }
        push(out, nl + "]")
      }
    }
    Json.Obj(fields) {
      if len(fields) == 0 {
        push(out, "{}")
      } else {
        push(out, "{")
        for i in 0..len(fields) {
          if i > 0 { push(out, ",") }
          push(out, inner)
          __json_quote(fields[i].key, out)
          push(out, colon)
          __json_write(fields[i].value, out, indent, level + 1)
        }
        push(out, nl + "}")
      }
    }
  }
}

// The value as JSON text on one line.
fn json_text(v: Json) -> Str {
  let out: [Str] = []
  __json_write(v, out, 0, 0)
  return join(out, "")
}

// The value as JSON text over several lines, indented by two spaces per level.
fn json_pretty(v: Json) -> Str {
  let out: [Str] = []
  __json_write(v, out, 2, 0)
  return join(out, "")
}

// The field `key` of an object; none if v is not an object or has no such field.
fn json_field(v: Json, key: Str) -> Json? {
  match v {
    Json.Obj(fields) {
      for f in fields {
        if f.key == key { return some(f.value) }
      }
    }
    _ { }
  }
  return none
}

// The elements of an array; an empty array for anything else.
fn json_items(v: Json) -> [Json] {
  match v {
    Json.Arr(items) { return items }
    _ { }
  }
  let empty: [Json] = []
  return empty
}

// The text of a string value; none for anything else.
fn json_string(v: Json) -> Str? {
  match v {
    Json.Str(s) { return some(s) }
    _ { return none }
  }
}

// A whole number; none for anything else (also for a number with a fraction).
fn json_int(v: Json) -> Int? {
  match v {
    Json.Int(n) { return some(n) }
    _ { return none }
  }
}

// A number as a Float (an Int value is converted); none for anything else.
fn json_number(v: Json) -> Float? {
  match v {
    Json.Num(x) { return some(x) }
    Json.Int(n) { return some(Float(n)) }
    _ { return none }
  }
}

fn json_bool(v: Json) -> Bool? {
  match v {
    Json.Bool(b) { return some(b) }
    _ { return none }
  }
}

// ---- threads and channels (native programs) ----
// A thread runs a function next to the one that started it, in the same process.
// Threads share no memory: each has its own heap, and a value sent through a
// channel arrives as a copy. A panic in any thread stops the whole program.

// A running thread (see thread_start).
struct Thread { id: Int }

// A queue of values of type T between threads (see chan_new).
struct Chan<T> { id: Int }

struct __Cell<T> { v: T }
struct __Got<T> { var c: __Cell<T>? }

// Starts a thread that runs f. Whoever calls thread_start needs the effects of f.
// The function gets copies of the values it captured.
fn thread_start(f: fn() uses io, fs, time, env, rand, net, proc, dev, ffi) -> Thread {
  let id = __thread_start(f)
  if id == -1 { panic("too many threads: at most 256 may run or wait to be waited for at once") }
  if id < 0 { panic("the system could not start a thread") }
  return Thread(id: id)
}

// Waits until the thread has ended. Each thread is waited for once.
fn thread_wait(t: Thread) {
  let r = __thread_wait(t.id)
  if r == -2 { panic("a thread cannot wait for itself") }
  if r != 0 { panic("this thread was already waited for") }
}

// Whether the thread has ended (it still has to be waited for).
fn thread_done(t: Thread) -> Bool {
  let r = __thread_done(t.id)
  if r < 0 { panic("this thread was already waited for") }
  return r == 1
}

// A new, empty channel; give its type: `let c: Chan<Int> = chan_new()`.
fn chan_new<T>() -> Chan<T> {
  let id = __chan_new()
  if id < 0 { panic("too many channels: at most 4096 may be open at once") }
  let c: Chan<T> = Chan(id: id)
  return c
}

// Puts a copy of v at the end of the channel (it never waits). Panics if the channel is closed.
fn chan_send<T>(c: Chan<T>, v: T) {
  if __chan_send(c.id, __Cell(v: v)) != 0 { panic("send on a closed channel") }
}

// Takes the oldest value, waiting until there is one; none once the channel is closed and empty.
fn chan_recv<T>(c: Chan<T>) -> T? {
  return __chan_take(c, -1)
}

// Like chan_recv, but waits at most ms milliseconds (0: does not wait); none if no value came.
fn chan_recv_for<T>(c: Chan<T>, ms: Int) -> T? {
  return __chan_take(c, max(ms, 0))
}

// Closes the channel: values already sent can still be taken, then chan_recv gives none.
fn chan_close<T>(c: Chan<T>) {
  let _ = __chan_close(c.id)
}

// The number of values waiting in the channel.
fn chan_len<T>(c: Chan<T>) -> Int {
  return __chan_len(c.id)
}

// Takes a value from whichever of the channels has one, waiting until one does: the index
// of that channel and the value; none once every channel is closed and empty.
fn chan_recv_any<T>(cs: [Chan<T>]) -> (Int, T)? {
  return __chan_take_any(cs, -1)
}

// Like chan_recv_any, but waits at most ms milliseconds; none also when no value came in time.
fn chan_recv_any_for<T>(cs: [Chan<T>], ms: Int) -> (Int, T)? {
  return __chan_take_any(cs, max(ms, 0))
}

// Waits until every thread of the list has ended.
fn thread_wait_all(ts: [Thread]) {
  for t in ts { thread_wait(t) }
}

fn __chan_take_any<T>(cs: [Chan<T>], ms: Int) -> (Int, T)? {
  if len(cs) == 0 { return none }
  if len(cs) > 256 { panic("chan_recv_any: at most 256 channels") }
  for i, c in cs {
    for b in 0..8 { __mem8(4096 + i * 8 + b, (c.id >> (b * 8)) & 255) }
  }
  let g: __Got<T> = __Got(c: none)
  let k = __chan_recv_any(4096, len(cs), ms, g)
  if k < 0 { return none }
  match g.c {
    some(cell) { return some((k, cell.v)) }
    none { return none }
  }
}

fn __chan_take<T>(c: Chan<T>, ms: Int) -> T? {
  let g: __Got<T> = __Got(c: none)
  let _ = __chan_recv(c.id, ms, g)
  match g.c {
    some(cell) { return some(cell.v) }
    none { return none }
  }
}
