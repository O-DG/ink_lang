// tuple parts are typed and numbered; the names of `let (a, b)` must match the parts
fn f() -> (Int, Str) { return (1, "a") }
fn main() {
  let t = f()
  let a: Int = t.1
  let b = t.5
  let c: (Int, Int) = f()
  let (x, y, z) = f()
}
//! E0300@5
//! E0204@6
//! E0300@7
//! E0300@8
