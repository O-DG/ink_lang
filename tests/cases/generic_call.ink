// A generic function may call a value of a type parameter; whether that is valid
// is decided per instance, and an unused generic is not rejected for it.
fn run<F>(f: F) uses io { f() }
fn twice<F>(f: F, x: Int) -> Int { return f(f(x)) }
fn unused<G>(g: G) -> Int { return g(1, 2) }
fn hi() uses io { print("hi") }
fn inc(x: Int) -> Int { return x + 1 }
fn main() uses io {
  run(hi)
  print(Str(twice(inc, 5)))
}
//> hi
//> 7
