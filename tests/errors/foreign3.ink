fn apply(f: fn(Int) -> Int) -> Int { return f(1) }
fn main() uses io {
  print(Str(apply((x) => x + 1)))
}
//! E0100@3
