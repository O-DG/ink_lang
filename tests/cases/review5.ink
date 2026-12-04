// Regression tests for the fifth adversarial review.
fn id(x: Int) -> Int { return x }

fn main() uses io {
  // a unary minus applies to the whole method chain, also for literals
  let x = 5
  print(Str(-5.abs()))
  print(Str(-x.abs()))
  print(Str(-5.max(3)))
  print(Str(-2.5.floor()))
  print(Str(-9223372036854775808))
  print(Str(-5 + 2))
  // 250 nested levels are fine (the limit is 256)
  let deep = 1.id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id().id()
  print(Str(deep))
}
//> -5
//> -5
//> -5
//> -2.0
//> -9223372036854775808
//> -3
//> 1
