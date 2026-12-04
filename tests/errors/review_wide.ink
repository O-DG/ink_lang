struct P<A, B> { a: A, b: B }
fn f<T>(x: T, n: Int) -> Int {
  if n == 0 { return 0 }
  return f(P(a: x, b: x), n - 1)
}
fn w<T>(x: T, n: Int) -> Int {
  if n == 0 { return 0 }
  return w(fn(a: T, b: T) -> T { return a }, n - 1)
}
fn main() uses io {
  print(Str(f(1, 3)))
  print(Str(w(1, 3)))
  let xs: [fn() uses io, io] = []
  let ys: [fn() uses io] = xs
}
//! E0101@1
//! E0101@6
