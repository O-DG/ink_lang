// Module used by review7.ink.
enum Shape {
  Circle(Int)
  Empty
}
struct T { x: Int }
struct Box<T> { v: T }
const LIMIT: Int = 10

fn area(n: Int) -> Int { return n * 2 }
fn size(n: Int) -> Int { return n + 1 }

// a local that is not a function never hides the module's own function
fn locals() -> Int {
  let area = 5
  let size = 7
  return area(3) + area + size.size()
}

fn id<T>(v: T) -> T { return v }
fn unit() -> Shape { return Shape.Circle(1) }
fn shape_area(s: Shape) -> Int {
  match s {
    Shape.Circle(r) { return 3 * r * r }
    Shape.Empty { return 0 }
  }
}
