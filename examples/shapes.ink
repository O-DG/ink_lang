// Algebraic data types and exhaustive matching.
// Adding a new variant to Shape makes every non-exhaustive `match` a compile
// error (E0308) that lists exactly which arms are missing.

enum Shape {
  Circle(Float)
  Rect(Float, Float)
  Triangle(Float, Float, Float)
}

const PI: Float = 3.141592653589793

fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return PI * r * r }
    Shape.Rect(w, h) { return w * h }
    Shape.Triangle(a, b, c) {
      let p = (a + b + c) / 2.0
      return sqrt(p * (p - a) * (p - b) * (p - c))
    }
  }
}

fn name(s: Shape) -> Str {
  match s {
    Shape.Circle(_) { return "circle" }
    Shape.Rect(_, _) { return "rectangle" }
    Shape.Triangle(_, _, _) { return "triangle" }
  }
}

fn main() uses io {
  let shapes = [Shape.Circle(1.0), Shape.Rect(2.0, 3.5), Shape.Triangle(3.0, 4.0, 5.0)]
  var total = 0.0
  for s in shapes {
    print(name(s) + ": " + Str(area(s)))
    total = total + area(s)
  }
  print("total area: " + Str(total))
}
