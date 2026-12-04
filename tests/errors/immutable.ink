struct P { x: Int, var y: Int }
fn f(n: Int) {
  n = 2
}
fn main() {
  let a = 1
  a = 2
  a += 1
  let p = P(x: 1, y: 2)
  p.y = 3
  p.x = 3
  let s = "abc"
  s[0] = 65
  for i in 0..3 { i = 5 }
}
//! E0307@3
//! E0307@7
//! E0307@8
//! E0307@13
//! E0307@14
