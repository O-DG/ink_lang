fn f(n: Int) -> Int {
  if n > 0 { return 1 }
}
fn g(n: Int) -> Int {
  while n > 0 { return 1 }
}
fn h(n: Int) -> Int {
  while true { if n > 0 { break } }
}
fn ok1(n: Int) -> Int {
  if n > 0 { return 1 } else { return 2 }
}
fn ok2(n: Int) -> Int {
  while true { if n > 0 { return 1 } }
}
fn ok3() -> Int { panic("no") }
//! E0306@3
//! E0306@6
//! E0306@9
