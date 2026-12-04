fn helper() {
  print("not allowed")
}
fn timed() -> Int uses io {
  return clock_ns()
}
fn bad() uses gpu { }
fn main() uses io {
  helper()
}
//! E0400@2
//! E0400@5
//! E0401@7
