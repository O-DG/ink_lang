fn f() -> Int { return 1 }
fn g() -> Int! { return ok(1) }
fn main() {
  f()
  1 + 2
  let _ = f()
  g()
  let _ = g()
  f() == 1
}
//! E0305@5
//! E0305@7
//! E0305@9
