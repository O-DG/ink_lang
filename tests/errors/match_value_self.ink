// The variable of `let x = match` cannot be read in its own arms: in a later arm, with a type
// annotation, or in an anonymous function written in an arm.
fn later(n: Int) -> Str {
  let x = match n {
    0 { "a" }
    _ { x + "b" }
  }
  return x
}

fn annotated(n: Int) -> Int {
  let y: Int = match n {
    0 { y + 7 }
    _ { 2 }
  }
  return y
}

fn in_lambda(o: Int?) -> Int {
  let z = match o {
    some(v) {
      let h = fn() -> Int { return z }
      h() + v
    }
    none { 0 }
  }
  return z
}

fn main() { }
//! E0200@6
//! E0200@13
//! E0200@22
