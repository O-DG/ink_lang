fn half(x: Int) -> Int! {
  if x % 2 != 0 { return err("odd: " + Str(x)) }
  return ok(x / 2)
}

fn test_even() { assert(unwrap(half(4)) == 2, "half of 4") }

fn test_result_ok() -> Int! { return half(10) }

fn test_result_err() -> Int! { return half(7) }

fn test_trap() uses io {
  print("about to fail")
  let xs: [Int] = []
  print(Str(xs[2]))
}

fn test_assert() { assert(1 + 1 == 3, "arithmetic") }

fn test_slow() {
  var i = 0
  while true { i = (i + 1) % 10 }
}
fn helper_not_a_test(x: Int) -> Int { return x }
