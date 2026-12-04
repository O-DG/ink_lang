// a tuple has 2 to 4 parts, and `let (...)` takes all of them
fn main() {
  let (a, b) = (1, 2, 3)
  let t = (1, 2)
  print(Str(t.first))
}
//! E0300@3
//! E0204@5
