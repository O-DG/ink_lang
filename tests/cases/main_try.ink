// `try` in main gives the value; unwrap_or gives a fallback for an error.
fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd number " + Str(n)) }
  return ok(n / 2)
}

fn main() {
  let a = try half(8)
  let b = try half(a)
  try half(2)
  print(Str(a) + " " + Str(b) + " " + Str(unwrap_or(half(3), -1)) + " " + Str(unwrap_or(half(6), -1)))
}
//> 4 2 -1 3
