// both sides of `c ? a : b` have one type, and c is a Bool
fn main() uses io {
  let n = 3
  let a = n > 0 ? "a" : 3
  let b = n ? 1 : 2
  print(n > 1 ? "x" : "y")
}
//! E0300@4
//! E0300@5
