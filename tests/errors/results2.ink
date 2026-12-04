fn risky() -> Int! { return ok(1) }
fn plain() -> Int {
  let v = try risky()
  return v
}
fn wrong() -> Int! {
  return 5
}
fn ok() { }
fn main() {
  risky()
  let a = err("x")
  let b: Int = risky()
  let c = try 5
  match risky() {
    ok(v) { }
  }
  let ok = 1
}
//! E0316@3
//! E0300@7
//! E0201@9
//! E0305@11
//! E0304@12
//! E0300@13
//! E0303@14
//! E0308@15
