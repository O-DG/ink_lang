// The index arithmetic of a pre-checked loop overflows: the checked version runs and traps.
fn sum(xs: [Int], base: Int, n: Int) -> Int {
  var s = 0
  for j in 0..n { s += xs[base * 2 + j] }
  return s
}

fn main() uses io {
  let xs = [1, 2, 3, 4]
  print(Str(sum(xs, 1, 2)))
  print(Str(sum(xs, 4611686018427387904, 0)))
  print(Str(sum(xs, 4611686018427387904, 1)))
}
//> 7
//> 0
//trap: integer overflow at line 4
