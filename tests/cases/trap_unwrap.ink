fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let a = parse_int("x")
  print(Str(unwrap(a) + n))
}
//trap: unwrap of none at line 5
