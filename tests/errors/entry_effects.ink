// only entry points get their effects without a declaration
fn helper() -> Int {
  print("no")
  return 1
}
fn test_caller() { test_called() }
fn test_called() { print("x") }
fn main() {
  let f = fn() { print("lam") }
  f()
  print(Str(helper()))
}
//! E0400@3
//! E0400@7
//! E0400@9
