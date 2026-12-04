// A module: imported with `import "lib/geom.ink" as geom`.
struct Point { x: Int, y: Int }
struct Pair<A, B> { first: A, second: B }
enum Shape {
  Circle(Int)
  Rect(Point, Point)
  Empty
}
const ORIGIN_NAME: Str = "origin"

fn origin() -> Point { return Point(x: 0, y: 0) }

fn area(s: Shape) -> Int {
  match s {
    Shape.Circle(r) { return 3 * r * r }
    Shape.Rect(a, b) { return width(a, b) * (b.y - a.y) }
    Shape.Empty { return 0 }
  }
}

fn width(a: Point, b: Point) -> Int { return b.x - a.x }

fn first_or<T>(xs: [T], fallback: T) -> T {
  if len(xs) == 0 { return fallback }
  return xs[0]
}

fn describe(s: Shape) -> Str uses io {
  let count = area(s)          // a local may have the name of a function of another file
  print("describing")
  return ORIGIN_NAME + ":" + Str(count)
}

fn unit() -> Shape { return Shape.Circle(1) }
