// Tuples: (A, B) types, (a, b) values, t.0 parts, let (a, b) = ... destructuring.
fn min_max(xs: [Int]) -> (Int, Int) {
  var lo = xs[0]
  var hi = xs[0]
  for x in xs {
    lo = min(lo, x)
    hi = max(hi, x)
  }
  return (lo, hi)
}

fn divide(a: Int, b: Int) -> (Int, Int)! {
  if b == 0 { return err("division by zero") }
  return ok((a / b, a % b))
}

fn main() {
  let (lo, hi) = min_max([4, 9, 1, 7])
  let pair = min_max([5])
  print(Str(lo) + " " + Str(hi) + " " + Str(pair.0) + " " + Str(pair.1))
  let (q, r) = unwrap(divide(17, 5))
  print(Str(q) + " " + Str(r) + " " + Str(is_err(divide(1, 0))))
  let named: [(Str, Int)] = [("a", 1), ("b", 2), ("c", 3)]
  var total = 0
  var keys = ""
  for p in named {
    keys += p.0
    total += p.1
  }
  let triple = (1, "two", 3.5)
  let nested = ((1, 2), (3, 4))
  var (x, y) = (10, 20)
  x += y
  let deep = nested.1.0 + nested.0.1
  let quad: (Int, Int, Int, Int) = (1, 2, 3, 4)
  print(keys + " " + Str(total) + " " + triple.1 + " " + Str(triple.2) + " " + Str(deep) + " " + Str(x) + " " + Str(quad.3))
  let m: Map<(Int, Str)> = {"k": (7, "seven")}
  if let some(v) = m["k"] { print(Str(v.0) + v.1) }
  let (_, second) = (0, "kept")
  print(second)
}
//> 1 9 5 5
//> 3 2 true
//> abc 6 two 3.5 5 30 4
//> 7seven
//> kept
