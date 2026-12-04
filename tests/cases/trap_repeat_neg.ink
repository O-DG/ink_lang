fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let x = 0 - n
  print(Str(len([0; x])))
}
//trap: invalid array length at line 5
