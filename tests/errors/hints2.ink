enum Color { Red, Green }
fn half(n: Int) -> Int! { return ok(n / 2) }
fn main() uses io {
  let c = Red
  let x: Int? = null
  let t = True
  print(Str(half(4) + 1))
  let v = try half(4)
}
//! E0200@4
//! E0200@5
//! E0200@6
//! E0303@7
