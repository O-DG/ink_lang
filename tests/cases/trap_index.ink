fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let a = [1, 2, 3]
  print(Str(a[n + 2]))
}
//trap: index out of bounds at line 5
