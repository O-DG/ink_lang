// a match on values needs `_` as its last arm, and values of the subject's type
fn f(s: Str) -> Int {
  match s {
    "a" { return 1 }
    2 { return 2 }
    _ { return 3 }
  }
}
fn main() { }
//! E0300@5
