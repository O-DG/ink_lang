// Built-in types are opaque, and unbounded generic recursion is reported.
fn grow<T>(x: T, n: Int) -> Int {
  if n == 0 { return 0 }
  return grow([x], n - 1)
}
fn main() {
  let m: Map<Int> = map_new()
  map_set(m, "a", 1)
  let r = m.root
  m.count = 12345
  let n: __MapNode<Int>? = none
  let fake: Map<Int> = Map(root: none, count: 5)
  let d = grow(1, 3)
}
//! E0101@2
//! E0204@9
//! E0204@10
//! E0206@11
//! E0206@12
