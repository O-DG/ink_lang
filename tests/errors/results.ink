fn risky() -> Int! { return ok(1) }
fn plain() -> Int {
  let v = try risky()
  return v
}
fn wrong() -> Int! {
  return 5
}
fn main() {
  risky()
  let a = err("x")
  let b: Int = risky()
  let c = try 5
  match risky() {
    ok(v) { }
  }
  let ok = 1
  let d = 'ab'
}
//! E0001@18
