// Generic functions that are never called are still checked.
struct Box<T> { var value: T }
fn helper<T>(xs: [T]) -> Int { return len(xs) }
fn fine<T, U>(xs: [T], f: fn(T) -> U, b: Box<T>) -> [U] {
  let out: [U] = []
  for x in xs { push(out, f(x)) }
  b.value = xs[0]
  let n = helper(xs) + helper(out)
  if n > 0 { return out }
  return out
}
fn broken<T>(xs: [T]) -> T {
  let n: Int = "text"
  prnt("x")
  print("no io declared")
  let m = helper(xs, 1)
  return undefined_thing
}
fn no_return<T>(x: T) -> T { }
fn main() { }
//! E0300@13
//! E0200@14
//! E0400@15
//! E0301@16
//! E0200@17
//! E0306@19
