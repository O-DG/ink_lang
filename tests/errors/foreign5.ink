fn id<T>(x: T) -> T { return x }
fn main() uses io {
  print(Str(id<Int>(3)))
}
//! E0100@3
