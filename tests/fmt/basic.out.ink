// comment at top
struct P { x: Int,
  y: Int }

enum Shape {
  Circle(Float)
  Empty
}

fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return 3.0 * r
        * r }
    Shape.Empty {
      // nothing
      return 0.0 }
  }
}

fn main() uses io {
  let xs = [1,
    2,
    3]
  let f = fn(x: Int) -> Int {
    return x + len(xs)
  }
  print(Str(f(1))
    + "!")
  print(Str(area(Shape.Circle(2.0))))
}
