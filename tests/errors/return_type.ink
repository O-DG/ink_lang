fn f() { return 1 }
fn g() -> Int { return }
fn h() -> Int { return "x" }
fn v() { }
fn main() {
  let x = v()
}
//! E0300@1
//! E0300@2
//! E0300@3
//! E0314@6
