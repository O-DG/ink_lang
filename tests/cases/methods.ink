// Method call syntax: x.f(a, b) is exactly f(x, a, b).
struct Counter { var n: Int, step: fn(Int) -> Int }
enum Shape {
  Circle(Float)
  Empty
}

fn bump(c: Counter) { c.n = c.step(c.n) }
fn double(x: Int) -> Int { return x * 2 }
fn first<T>(xs: [T]) -> T? {
  if xs.len() == 0 { return none }
  return some(xs[0])
}
fn area(s: Shape) -> Float {
  match s {
    Shape.Circle(r) { return r * r }
    Shape.Empty { return 0.0 }
  }
}
fn parse(s: Str) -> Int! {
  return ok(s.trim().parse_int() ?? -1)
}
fn total(xs: [Int]) -> Int! {
  var sum = 0
  for x in xs { sum += x }
  let extra = try "7".parse()
  return ok(sum + extra)
}

fn main() uses io {
  let xs = [3, 1, 2]
  xs.push(4)
  print(Str(xs.len()))
  print("  hi  ".trim().len().double().Str())
  let c = Counter(n: 1, step: double)
  c.bump()
  c.bump()
  print(c.n.Str())
  print(Str(xs.first() ?? -1))
  let m: Map<Int> = map_new()
  m.map_set("a", 5)
  print(Str(m.map_get("a") ?? 0))
  print("a,b,c".split(",").join("+"))
  print(Str(xs.pop().max(10)))
  print(Shape.Circle(2.0).area().Str())
  print(Shape.Empty.area().Str())
  print(Str(xs.total().unwrap()))
  let add = fn(a: Int, b: Int) -> Int { return a + b }
  print(Str(xs[0].add(40)))
  ("done" + "!").print()
}
//> 4
//> 4
//> 4
//> 3
//> 5
//> a+b+c
//> 10
//> 4.0
//> 0.0
//> 13
//> 43
//> done!
