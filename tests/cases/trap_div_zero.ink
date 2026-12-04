fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = 10
  print(Str(x / (n - 1)))
}
//trap: division by zero at line 5
