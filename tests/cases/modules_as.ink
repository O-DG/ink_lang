// Named modules: the declarations of the imported file are used as geom.name.
import "lib/geom.ink" as geom

fn area(x: Int) -> Int { return x * 100 }     // no clash with geom.area
fn width() -> Int { return 7 }

fn total(shapes: [geom.Shape]) -> Int {
  var sum = 0
  for s in shapes { sum += geom.area(s) }
  return sum
}

fn name(s: geom.Shape) -> Str {
  match s {
    geom.Shape.Circle(r) { return "circle " + Str(r) }
    geom.Shape.Rect(_, _) { return "rect" }
    geom.Shape.Empty { return "empty" }
  }
}

fn main() uses io {
  let p = geom.Point(x: 3, y: 4)
  let o = geom.origin()
  let shapes = [geom.Shape.Circle(2), geom.Shape.Rect(o, p), geom.Shape.Empty, geom.unit()]
  print(Str(total(shapes)))
  print(Str(area(2)) + " " + Str(width()) + " " + Str(geom.width(o, p)))
  for s in shapes { print(name(s)) }
  print(geom.ORIGIN_NAME)
  print(geom.describe(shapes[0]))
  let pair: geom.Pair<Int, Str> = geom.Pair(first: 1, second: "one")
  print(Str(pair.first) + pair.second)
  print(Str(geom.first_or([5, 6], 0)) + geom.first_or(["a"], "z"))
  let f = geom.area
  print(Str(f(geom.Shape.Circle(1))))
}
//> 27
//> 200 7 3
//> circle 2
//> rect
//> empty
//> circle 1
//> origin
//> describing
//> origin:12
//> 1one
//> 5a
//> 3
