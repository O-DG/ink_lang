fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let a = [1, 2, 3]
  print(Str(a[4294967296 * n]))
}
//trap: index out of bounds at line 5
