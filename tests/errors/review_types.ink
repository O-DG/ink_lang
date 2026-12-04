// Regression tests from the adversarial review: function types must not be
// confused with each other or with optionals/results of functions.
fn noop() { }
fn g() -> Int { return 42 }
fn h() -> Int! { return ok(7) }
fn mk<T>(x: T) -> fn() -> T uses io {
  return fn() -> T uses io { print("LEAK") return x }
}
fn pure_call(f: fn() -> fn() uses io) {
  let _ = f()
}
fn take(f: fn() -> Int?) -> Int {
  return unwrap(f()) + 1
}
fn opt_fn(f: (fn() -> Int)?) -> Int {
  match f {
    some(real) { return real() }
    none { return 0 }
  }
}
fn main() {
  let m = mk(noop)
  pure_call(m)
  let o = some(g)
  let a = take(o)
  let b = opt_fn(o)
  let c = opt_fn(g)
  var r = ok(g)
  r = h
  let x = panic("a")
  let xs = [panic("b")]
  let s = some(panic("c"))
  let fine = parse_int("1") ?? panic("d")
}
//! E0300@23
//! E0300@25
//! E0300@27
//! E0300@29
//! E0314@30
//! E0314@31
//! E0314@32
