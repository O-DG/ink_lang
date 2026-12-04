fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = 1e300
  print(Str(Int(x) + n))
}
//trap: float out of Int range (or NaN) in Int(x) at line 5
