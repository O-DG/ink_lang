fn half(n: Int) -> Int! { return ok(n / 2) }
fn pick() -> Int? { return none }
fn main() uses io {
  print(Str(pick() == 3))
  let a = half(4)!
}
//! E0100@6
