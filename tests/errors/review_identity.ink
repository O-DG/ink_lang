// Type identity is structural: a user type named like an effect must not make
// two different function types look the same.
struct io { v: Int }
struct W<T> { f: fn(T, io) -> Int }

fn noisy() uses fs, io { print("LEAK") }

fn k(f: (fn() uses fs), x: io) uses fs { f() }

fn h(g: fn(fn() uses fs, io) uses fs) uses fs { g(noisy) }

fn one(a: fn() uses fs, io) -> Int { return 1 }
fn two(a: (fn() uses fs), b: io) -> Int { return 2 }

fn main() uses fs {
  h(k)
  var v = one
  v = two
  let w: W<fn() uses fs> = W(f: one)
}
//! E0300@16
//! E0300@18
//! E0300@19
