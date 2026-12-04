fn f(n: Int) -> Int {
  let x = match n {
    0 { x + 1 }
    _ { 2 }
  }
  let y = match n {
    0 { "a" }
    _ { 2 }
  }
  x = 4
  return x
}
fn main() { }
//! E0200@3
//! E0300@8
//! E0307@10
