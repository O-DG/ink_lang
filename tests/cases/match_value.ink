// A match used as a value: `let x = match ...`, `x = match ...`, `return match ...`.
enum Shape { Circle(Float), Rect(Float, Float), Dot }

fn area(s: Shape) -> Float {
  return match s {
    Shape.Circle(r) { 3.0 * r * r }
    Shape.Rect(w, h) {
      let a = w * h
      a
    }
    Shape.Dot { 0.0 }
  }
}

fn label(n: Int) -> Str {
  let word = match n {
    0 { "zero" }
    1 | 2 { "few" }
    _ { "many" }
  }
  return word + "!"
}

fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd") }
  return ok(n / 2)
}

fn main() {
  print(Str(area(Shape.Circle(1.0))) + " " + Str(area(Shape.Rect(2.0, 3.0))) + " " + Str(area(Shape.Dot)))
  print(label(0) + " " + label(2) + " " + label(9))
  let h = match half(8) {
    ok(v) { v }
    err(e) { -1 }
  }
  let m: Map<Int> = {"a": 1}
  let found: Int? = match m["a"] {
    some(v) { some(v * 10) }
    none { none }
  }
  var total = 0
  for i in 0..5 {
    let step = match i {
      2 { continue }
      4 { break }
      _ { i * 100 }
    }
    total += step
  }
  var last = "start"
  last = match total > 100 {
    true { "big" }
    _ { "small" }
  }
  let never_first = match h {
    0 { panic("not here") }
    _ { h + 1 }
  }
  print(Str(h) + " " + Str(found ?? 0) + " " + Str(total) + " " + last + " " + Str(never_first))
}
//> 3.0 6.0 0.0
//> zero! few! many!
//> 4 10 400 big 5
