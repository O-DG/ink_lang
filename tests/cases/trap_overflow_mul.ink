fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = 3037000500
  print(Str(x * (x + n - 1)))
}
//trap: integer overflow at line 5
