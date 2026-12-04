// `if let` needs `=` and a pattern that fits the value
fn g(x: Int?) -> Int {
  if let ok(v) = x { return v }
  return 1
}
fn main() { }
//! E0300@3
