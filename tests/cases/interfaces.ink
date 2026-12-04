// Polymorphism without traits: the operations a generic function needs are
// passed explicitly, as function values or as a struct of function values.
struct Ops<T> {
  less: fn(T, T) -> Bool
  show: fn(T) -> Str
}

struct Point { x: Int, y: Int }

fn int_ops() -> Ops<Int> {
  return Ops(less: fn(a: Int, b: Int) -> Bool { return a < b }, show: fn(a: Int) -> Str { return Str(a) })
}

fn point_ops() -> Ops<Point> {
  return Ops(
    less: fn(a: Point, b: Point) -> Bool { return a.x * a.x + a.y * a.y < b.x * b.x + b.y * b.y },
    show: fn(p: Point) -> Str { return "(" + Str(p.x) + ", " + Str(p.y) + ")" })
}

// insertion sort for any element type
fn sort<T>(xs: [T], ops: Ops<T>) {
  for i in 1..len(xs) {
    let v = xs[i]
    var j = i
    while j > 0 && ops.less(v, xs[j - 1]) {
      xs[j] = xs[j - 1]
      j -= 1
    }
    xs[j] = v
  }
}

fn show_all<T>(xs: [T], ops: Ops<T>) -> Str {
  let parts: [Str] = []
  for x in xs { push(parts, ops.show(x)) }
  return join(parts, " ")
}

fn largest<T>(xs: [T], less: fn(T, T) -> Bool) -> T? {
  if len(xs) == 0 { return none }
  var best = xs[0]
  for x in xs {
    if less(best, x) { best = x }
  }
  return some(best)
}

fn main() uses io {
  let ns = [5, 2, 9, 1]
  ns.sort(int_ops())
  print(ns.show_all(int_ops()))
  let ps = [Point(x: 3, y: 4), Point(x: 1, y: 1), Point(x: 0, y: 2)]
  ps.sort(point_ops())
  print(ps.show_all(point_ops()))
  print(Str(largest(ns, int_ops().less) ?? -1))
  let words = ["pear", "fig", "banana"]
  match largest(words, fn(a: Str, b: Str) -> Bool { return len(a) < len(b) }) {
    some(w) { print(w) }
    none { print("empty") }
  }
}
//> 1 2 5 9
//> (1, 1) (0, 2) (3, 4)
//> 9
//> banana
