// A generic function named test_... is not an entry point: it declares its effects
// like any other function (once it does, what calls it is asked for them too).
fn test_g<T>() -> T? {
  print("io")
  return none
}

fn pure() -> Int {
  let x: Int? = test_g()
  return x ?? 0
}

fn main() {
  let n = pure()
}
//! E0400@4
