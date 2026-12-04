fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = -9223372036854775807
  print(Str(x - n - n))
}
//trap: integer overflow at line 5
