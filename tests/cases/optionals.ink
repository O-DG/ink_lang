enum Color { Red, Green }
fn find_first_even(xs: [Int]) -> Int? {
  for x in xs {
    if x % 2 == 0 { return some(x) }
  }
  return none
}
fn first_word(s: Str) -> Str? {
  if len(s) == 0 { return none }
  return some(s)
}
fn describe(x: Int?) -> Str {
  match x {
    some(v) { return "some " + Str(v) }
    none { return "none" }
  }
}
fn main() uses io {
  print(describe(find_first_even([1, 3, 4, 5])))
  print(describe(find_first_even([1, 3])))
  print(Str(find_first_even([7]) ?? 99))
  print(Str(unwrap(find_first_even([8]))))
  print(first_word("") ?? "empty")
  print(first_word("w") ?? "empty")
  let f: Float? = some(2.5)
  print(Str(f ?? 0.0))
  let b: Bool? = none
  print(Str(b ?? true))
  let c: Color? = some(Color.Green)
  print(Str((c ?? Color.Red) == Color.Green))
  var o: Int? = none
  o = some(3)
  match o {
    some(_) { print("has") }
    none { print("empty") }
  }
  let xs: [Int?] = [some(1), none]
  print(describe(xs[0]) + ", " + describe(xs[1]))
  let empty: [Int] = []
  let nested = find_first_even(empty) ?? find_first_even([2]) ?? 5
  print(Str(nested))
}
//> some 4
//> none
//> 99
//> 8
//> empty
//> w
//> 2.5
//> true
//> true
//> has
//> some 1, none
//> 2
