// Cases from the second adversarial round: internal names, anonymous functions in tests,
// messages that name what the program wrote.
fn r() -> Int! { return err("e") }

fn test_a() {
  let f = fn() { print("lambda in a test") }
  f()
}

fn main() uses io {
  let o = __res_opt(r())
  let m2 = __map_of(["a"], [1])
  let m = {"a": 1}
  m["a"]
  let e = {}
  let n = 5
  if let some(x) = n { }
  print("x")
}
//! E0400@6
//! E0206@11
//! E0206@12
//! E0305@14
//! E0318@15
//! E0303@17
