fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let s = "abc"
  print(Str(s[n + 2]))
}
//trap: index out of bounds at line 5
