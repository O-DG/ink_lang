fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  print("before")
  panic("boom " + Str(n))
}
//> before
//trap: panic at line 5: boom 1
