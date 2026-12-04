fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  assert(n == 1, "fine")
  assert(n == 2, "n must be 2")
}
//trap: panic at line 5: n must be 2
