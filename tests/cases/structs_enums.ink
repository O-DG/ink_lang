struct Point { x: Float, y: Float }
struct Counter { var n: Int, name: Str }
enum Shape {
  Circle(Float)
  Rect(Float, Float)
  Empty
}
enum Color { Red, Green, Blue }
struct Node { value: Int, next: Node? }
enum Expr {
  Num(Int)
  Add(Expr, Expr)
  Mul(Expr, Expr)
  Neg(Expr)
}

fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return 3.0 * r * r }
    Shape.Rect(w, h) { return w * h }
    Shape.Empty { return 0.0 }
  }
}
fn color_name(c: Color) -> Str {
  match c {
    Color.Red { return "red" }
    _ { return "other" }
  }
}
fn eval(e: Expr) -> Int {
  match e {
    Expr.Num(n) { return n }
    Expr.Add(a, b) { return eval(a) + eval(b) }
    Expr.Mul(a, b) { return eval(a) * eval(b) }
    Expr.Neg(a) { return -eval(a) }
  }
}
fn list_sum(head: Node?) -> Int {
  var cur = head
  var total = 0
  while true {
    match cur {
      some(n) {
        total += n.value
        cur = n.next
      }
      none { return total }
    }
  }
}
fn bump(c: Counter) { c.n += 1 }

fn main() uses io {
  let p = Point(x: 1.5, y: 2.0)
  print(Str(p.x + p.y))
  let c = Counter(n: 0, name: "hits")
  bump(c)
  bump(c)
  c.n = c.n * 10
  print(c.name + "=" + Str(c.n))
  print(Str(area(Shape.Circle(2.0))) + " " + Str(area(Shape.Rect(2.0, 3.0))) + " " + Str(area(Shape.Empty)))
  print(color_name(Color.Red) + " " + color_name(Color.Blue))
  print(Str(Color.Green == Color.Green) + " " + Str(Color.Green != Color.Blue))
  let e = Expr.Add(Expr.Num(2), Expr.Mul(Expr.Num(3), Expr.Neg(Expr.Num(4))))
  print(Str(eval(e)))
  let l = Node(value: 1, next: some(Node(value: 2, next: some(Node(value: 3, next: none)))))
  print(Str(list_sum(some(l))))
  let shapes = [Shape.Empty, Shape.Circle(1.0)]
  var t = 0.0
  for s in shapes { t = t + area(s) }
  print(Str(t))
  match shapes[1] {
    Shape.Circle(_) { print("circle") }
    _ { print("not circle") }
  }
}
//> 3.5
//> hits=20
//> 12.0 6.0 0.0
//> red other
//> true true
//> -10
//> 6
//> 3.0
//> circle
