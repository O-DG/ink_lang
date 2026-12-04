// A seeded generator gives the same numbers on every back end; insert_at.
fn main() {
  let r = rng_new(42)
  print(Str(rng_next(r)) + " " + Str(rng_next(r)))
  let a = rng_new(7)
  let b = rng_new(7)
  var same = true
  var low = 0
  var in_range = true
  for i in 0..1000 {
    let x = rng_below(a, 10)
    if x != rng_below(b, 10) { same = false }
    if x < 0 || x > 9 { in_range = false }
    if x < 5 { low += 1 }
  }
  print(Str(same) + " " + Str(in_range) + " " + Str(low > 400 && low < 600))
  var sum = 0.0
  for i in 0..1000 {
    let f = rng_float(a)
    if f < 0.0 || f >= 1.0 { in_range = false }
    sum += f
  }
  print(Str(in_range) + " " + Str(sum > 450.0 && sum < 550.0))
  let xs = [1, 2, 3, 4, 5, 6, 7, 8]
  rng_shuffle(rng_new(1), xs)
  let ys = [1, 2, 3, 4, 5, 6, 7, 8]
  rng_shuffle(rng_new(1), ys)
  var line = ""
  for x in xs { line += Str(x) }
  var line2 = ""
  for y in ys { line2 += Str(y) }
  print(line + " " + Str(line == line2) + " " + Str(sum_ints(xs)))
  let zs = [10, 30]
  insert_at(zs, 1, 20)
  insert_at(zs, 0, 5)
  insert_at(zs, 4, 40)
  var out = ""
  for z in zs { out += Str(z) + " " }
  print(trim(out))
}
//> -4767286540954276203 2949826092126892291
//> true true true
//> true true
//> 34681572 true 36
//> 5 10 20 30 40
