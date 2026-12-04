fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let s = "abc"
  print(substr(s, 2, n))
}
//trap: panic at line 5: substr: range out of bounds
