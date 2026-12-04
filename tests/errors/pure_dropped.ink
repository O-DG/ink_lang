// The value of a standard function that changes nothing must be used.
fn mine(xs: [Int]) -> Int {
  push(xs, 1)
  return len(xs)
}
fn main() uses io {
  let xs = [3, 1, 2]
  reverse(xs)
  trim(" a ")
  sorted_by(xs, fn(a: Int, b: Int) -> Bool { return a < b })
  len(xs)
  mine(xs)
  pop(xs)
  let m: Map<Int> = {"a": 1}
  map_remove(m, "a")
  remove_at(xs, 0)
  rng_next(rng_new(1))
  unwrap(parse_int("3"))
  print(Str(len(xs)))
}
//! E0305@8
//! E0305@9
//! E0305@10
//! E0305@11
