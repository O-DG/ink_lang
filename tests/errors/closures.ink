fn quiet(f: fn(Int) -> Int) -> Int { return f(1) }
fn loud(x: Int) -> Int uses io {
  print("x")
  return x
}
fn run(f: fn() uses io) {
  f()
}
fn main() uses io {
  var count = 0
  let inc = fn() -> Int { return count + 1 }
  let a = quiet(loud)
  let b = quiet(fn(s: Str) -> Int { return 1 })
  let c = fn(x: Int) -> Int { print("no io here") return x }
  let d = fn(x: Int) -> Int { if x > 0 { return 1 } }
  let e = len
  let n = 5
  let f = n(1)
  let g = fn(n: Int) -> Int { return n }
  let h = quiet == quiet
}
//! E0400@7
//! E0317@11
//! E0300@12
//! E0300@13
//! E0400@14
//! E0306@15
//! E0302@16
//! E0200@18
//! E0202@19
//! E0303@20
