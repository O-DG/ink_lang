fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  assert(n == 1)
  print("still here")
  assert(n == 2)
}
//> still here
//trap: panic at line 6: assertion failed
