fn one() -> Int { return 1 }
fn main() uses io {
  let n = one()
  let a: [Int] = []
  print(Str(pop(a) + n))
}
//trap: pop from empty array at line 5
