struct Point { x: Int, y: Int }
fn half(n: Int) -> Int? {
  if n % 2 == 0 { return some(n / 2) }
  return none
}
fn double(n: Int) -> Int {
  n * 2
}
fn save() -> Bool! { return ok(true) }
fn main() uses io {
  let n = half(4)
  print(Str(n + 1))
  print(Str(3 * 2.5))
  let m: Map<Int> = map_new()
  print(Str(m.len()))
  let p = Point(x: 1, y: 2)
  print(Str(p.sum()))
  save()
  print(Str(save() + 1))
}
//! E0305@7
//! E0303@12
//! E0300@13
//! E0303@15
//! E0200@17
//! E0305@18
//! E0303@19
