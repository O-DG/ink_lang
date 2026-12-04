// Int operations around the limits that matter to the back ends: 2^31, 2^53
// (where the JavaScript back end switches representation) and 2^63.
struct Rng { var s: Int }

fn next(r: Rng) -> Int {
  var x = r.s
  x = x ^ (x << 13)
  x = x ^ ((x >> 7) & 144115188075855871)
  x = x ^ (x << 17)
  r.s = x
  return x
}

// a value of a random size: up to 2^bits in magnitude, either sign
fn sized(r: Rng, bits: Int) -> Int {
  let v = next(r)
  if bits >= 63 { return v }
  let m = (v >> 1) & ((1 << bits) - 1)
  if (v & 1) == 1 { return 0 - m }
  return m
}

fn pick_bits(r: Rng) -> Int {
  let sizes = [1, 8, 16, 30, 31, 32, 33, 52, 53, 54, 62, 63]
  return sizes[((next(r) >> 3) & 1023) % len(sizes)]
}

fn mix(h: Int, v: Int) -> Int { return (h ^ v) *% 1099511628211 }

fn main() uses io {
  let r = Rng(s: 88172645463325252)
  var h = 1469598103934665603
  var checked = 0
  for round in 0..20000 {
    let ba = pick_bits(r)
    let bb = pick_bits(r)
    let a = sized(r, ba)
    let b = sized(r, bb)
    // wrapping operations: any operands
    h = mix(h, a +% b)
    h = mix(h, a -% b)
    h = mix(h, a *% b)
    h = mix(h, a & b)
    h = mix(h, a | b)
    h = mix(h, a ^ b)
    let sh = (b & 63)
    h = mix(h, a << sh)
    h = mix(h, a >> sh)
    if a < b { h = mix(h, 1) }
    if a == b { h = mix(h, 2) }
    if b != 0 && !(a == -9223372036854775807 - 1 && b == -1) {
      h = mix(h, a / b)
      h = mix(h, a % b)
    }
    // checked operations: only where the result fits
    if ba <= 61 && bb <= 61 {
      h = mix(h, a + b)
      h = mix(h, a - b)
      h = mix(h, 0 - a)
      checked += 1
    }
    if ba + bb <= 62 {
      h = mix(h, a * b)
      checked += 1
    }
    h = mix(h, Int(Float(sized(r, 53))))
    h = mix(h, len(Str(a)))
    match parse_int(Str(a)) {
      some(v) {
        if v != a { panic("parse_int(Str(a)) != a") }
      }
      none { panic("parse_int failed") }
    }
  }
  print(Str(h))
  print(Str(checked))
  // exact values at the edges
  let p53 = 9007199254740992
  print(Str(p53 - 1) + " " + Str(p53) + " " + Str(p53 + 1) + " " + Str(0 - p53) + " " + Str(0 - p53 - 1))
  print(Str((p53 - 1) + (p53 - 2)) + " " + Str(94906267 * 94906267) + " " + Str(3037000499 * 3037000499))
  print(Str(9223372036854775807) + " " + Str(-9223372036854775807 - 1) + " " + Str(9223372036854775807 +% 1))
  print(Str((p53 + 1) / 3) + " " + Str((p53 + 1) % 1000) + " " + Str(-7 / 2) + " " + Str(-7 % 2) + " " + Str(7 / -2) + " " + Str(-4 % 2))
  print(Str(1 << 62) + " " + Str(1 << 63) + " " + Str(-1 >> 1) + " " + Str(-9 >> 1) + " " + Str(5 << 60))
  print(Str(Float(p53 + 1)) + " " + Str(Int(9007199254740993.0)) + " " + Str(Int(-0.5)) + " " + Str(Float(0 * -5)))
  var i = p53 - 2
  var steps = 0
  for k in p53 - 2..p53 + 3 {
    i = k
    steps += 1
  }
  print(Str(i) + " " + Str(steps))
  let xs = [10, 20, 30]
  print(Str(xs[2]) + " " + Str(p53 * 512 + 1))
}
//> -3973837962088324848
//> 20984
//> 9007199254740991 9007199254740992 9007199254740993 -9007199254740992 -9007199254740993
//> 18014398509481981 9007199515875289 9223372030926249001
//> 9223372036854775807 -9223372036854775808 -9223372036854775808
//> 3002399751580331 993 -3 -1 -3 0
//> 4611686018427387904 -9223372036854775808 -1 -5 5764607523034234880
//> 9007199254740992.0 9007199254740992 0 0.0
//> 9007199254740994 5
//> 30 4611686018427387905
