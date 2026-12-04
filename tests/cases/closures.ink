// First-class functions and closures (capture by value).
struct Button { label: Str, on_click: fn(Int) -> Str }

fn double(x: Int) -> Int { return x * 2 }
fn shout(s: Str) uses io { print(s + "!") }

fn apply(f: fn(Int) -> Int, x: Int) -> Int { return f(x) }

fn map(xs: [Int], f: fn(Int) -> Int) -> [Int] {
  let out: [Int] = []
  for x in xs { push(out, f(x)) }
  return out
}

fn filter(xs: [Int], keep: fn(Int) -> Bool) -> [Int] {
  let out: [Int] = []
  for x in xs {
    if keep(x) { push(out, x) }
  }
  return out
}

fn fold(xs: [Int], init: Int, f: fn(Int, Int) -> Int) -> Int {
  var acc = init
  for x in xs { acc = f(acc, x) }
  return acc
}

fn adder(n: Int) -> fn(Int) -> Int {
  return fn(x: Int) -> Int { return x + n }
}

fn compose(f: fn(Int) -> Int, g: fn(Int) -> Int) -> fn(Int) -> Int {
  return fn(x: Int) -> Int { return g(f(x)) }
}

fn each(xs: [Str], f: fn(Str) uses io) uses io {
  for x in xs { f(x) }
}

fn show(xs: [Int]) -> Str {
  let parts: [Str] = []
  for x in xs { push(parts, Str(x)) }
  return "[" + join(parts, ", ") + "]"
}

fn counter_from(start: Int) -> [fn() -> Int] {
  let fs: [fn() -> Int] = []
  for i in start..start + 3 {
    push(fs, fn() -> Int { return i * 10 })     // each closure keeps its own i
  }
  return fs
}

fn main() uses io {
  print(Str(apply(double, 21)))
  let xs = [1, 2, 3, 4, 5, 6]
  print(show(map(xs, double)))
  print(show(filter(xs, fn(x: Int) -> Bool { return x % 2 == 0 })))
  print(Str(fold(xs, 0, fn(a: Int, b: Int) -> Int { return a + b })))
  let add10 = adder(10)
  let add10_then_double = compose(add10, double)
  print(Str(add10(5)) + " " + Str(add10_then_double(5)) + " " + Str(adder(1)(1)))
  let scale = 3
  let label = "x"
  let fmt = fn(v: Int) -> Str { return label + Str(v * scale) }
  print(fmt(7))
  each(["a", "b"], shout)
  each(["c"], fn(s: Str) uses io { print("<" + s + ">") })
  let b = Button(label: "ok", on_click: fn(n: Int) -> Str { return "clicked " + Str(n) })
  print(b.label + ": " + b.on_click(2))
  var total = 0
  for f in counter_from(4) { total += f() }
  print(Str(total))
  let fns = [double, adder(100), fn(x: Int) -> Int { return -x }]
  print(Str(fns[0](1)) + " " + Str(fns[1](1)) + " " + Str(fns[2](1)))
  // nested closures capture through two levels
  let base = 1000
  let outer = fn(a: Int) -> fn(Int) -> Int {
    return fn(c: Int) -> Int { return base + a + c }
  }
  print(Str(outer(20)(3)))
  // a local named like a function still calls the function unless it holds a function
  let double_it = double
  print(Str(double_it(8)))
  let safe = fn(a: Int, d: Int) -> Int! {
    if d == 0 { return err("div by zero") }
    return ok(a / d)
  }
  match safe(1, 0) {
    ok(v) { print(Str(v)) }
    err(m) { print(m) }
  }
  print(Str(apply(fn(x: Int) -> Int { return x * 9223372036854775807 }, 2)))
}
//> 42
//> [2, 4, 6, 8, 10, 12]
//> [2, 4, 6]
//> 21
//> 15 30 2
//> x21
//> a!
//> b!
//> <c>
//> ok: clicked 2
//> 150
//> 2 101 -1
//> 1023
//> 16
//> div by zero
//trap: integer overflow at line 94
