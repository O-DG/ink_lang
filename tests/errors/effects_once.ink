fn low(n: Int) -> Int {
  print("a")
  print("b")
  let t = clock_ns()
  return n + t
}
fn mid(n: Int) -> Int { return low(n) + 1 }
fn top(n: Int) -> Int { return mid(n) + 1 }
fn main() { print(Str(top(1))) }
//! E0400@2
//! E0400@4
//! E0400@7
//! E0400@8
