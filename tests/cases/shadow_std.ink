// A program may define functions named like standard ones; the standard library
// keeps using its own versions internally.
fn min(a: Float, b: Float) -> Float {
  if a < b { return a }
  return b
}

fn join(a: Str, b: Str) -> Str { return a + "+" + b }

fn trim(s: Str) -> Str { return "[" + s + "]" }

fn find(xs: [Int], want: Int) -> Bool {
  for x in xs {
    if x == want { return true }
  }
  return false
}

fn main() uses io {
  print(Str(min(2.5, 1.5)))
  print(join("a", "b"))
  print(trim(" x "))
  print(Str(find([1, 2, 3], 2)))
  // these standard functions call the standard min, join and find
  let parts = split("a,b,,c", ",")
  print(Str(len(parts)) + " " + Str(max(3, 4)) + " " + Str(starts_with("abc", "ab")))
  let m: Map<Int> = map_new()
  map_set(m, "k", 1)
  print(Str(map_len(m)) + " " + Str(1.0 / 3.0) + " " + Str(parse_float("2.5e3") ?? 0.0))
}
//> 1.5
//> a+b
//> [ x ]
//> true
//> 4 4 true
//> 1 0.3333333333333333 2500.0
