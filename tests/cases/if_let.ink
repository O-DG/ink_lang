// `if let PATTERN = value { } else { }` and `while let PATTERN = value { }`.
enum Shape { Circle(Float), Rect(Float, Float), Dot }

fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd " + Str(n)) }
  return ok(n / 2)
}

fn first_even(xs: [Int]) -> Int? {
  for x in xs {
    if x % 2 == 0 { return some(x) }
  }
  return none
}

fn describe(s: Shape) -> Str {
  if let Shape.Circle(r) = s {
    return "circle " + Str(r)
  } else if let Shape.Rect(w, h) = s {
    return "rect " + Str(w * h)
  }
  return "other"
}

fn take(xs: [Int]) -> Int? { return len(xs) == 0 ? none : some(pop(xs)) }

fn total(xs: [Int]) -> Int {
  var sum = 0
  while let some(x) = take(xs) {
    if x < 0 { continue }
    if x > 100 { break }
    sum += x
  }
  return sum
}

fn main() {
  if let some(v) = first_even([3, 8, 5]) { print("even " + Str(v)) } else { print("none") }
  if let some(v) = first_even([3, 5]) {
    print("even " + Str(v))
  } else {
    print("no even number")
  }
  if let ok(h) = half(10) { print("half " + Str(h)) }
  if let ok(h) = half(7) { print("half " + Str(h)) } else { print("not halved") }
  if let err(e) = half(7) { print(e) }
  if let none = first_even([1]) { print("empty") }
  print(describe(Shape.Circle(1.5)) + ", " + describe(Shape.Rect(2.0, 3.0)) + ", " + describe(Shape.Dot))
  print(Str(total([500, 7, -1, 5, 4])) + " " + Str(total([])))
  let m: Map<Int> = map_new()
  m["k"] = 2
  if let some(n) = m["k"] {
    if let some(z) = m["zz"] { print(Str(n + z)) } else { print("k=" + Str(n)) }
  }
}
//> even 8
//> no even number
//> half 5
//> not halved
//> odd 7
//> empty
//> circle 1.5, rect 6.0, other
//> 16 0
//> k=2
