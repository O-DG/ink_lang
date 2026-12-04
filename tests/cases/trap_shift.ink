fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = 1
  print(Str(x << (n + 63)))
}
//trap: shift amount out of range (must be 0..63) at line 5
