// `cond ? a : b`: only the chosen side is evaluated; loosest binding, right-associative.
struct P { x: Int, name: Str }

struct Count { var n: Int }

fn bump(c: Count, n: Int) -> Int {
  c.n += 1
  return n
}

fn sign(n: Int) -> Str { return n < 0 ? "neg" : n == 0 ? "zero" : "pos" }

fn pick(n: Int) -> Int? { return n > 0 ? some(n) : none }

fn safe_div(a: Int, b: Int) -> Int! { return b == 0 ? err("zero") : ok(a / b) }

fn main() uses io {
  let a = 5
  let b = a > 3 ? 1 : 2
  print(Str(b) + " " + Str(a > 9 ? 1 : 2) + " " + sign(-4) + " " + sign(0) + " " + sign(7))
  let c = Count(n: 0)
  let v = a > 3 ? bump(c, 10) : bump(c, 20)
  print(Str(v) + " " + Str(c.n))
  print(Str(a + 1 > 5 && a < 9 ? a * 2 : a - 1) + " " + Str(pick(3) ?? 0) + " " + Str(pick(-3) ?? 0))
  let f = a % 2 == 1 ? 1.5 : 2.5
  let p = a > 0 ? P(x: 1, name: "one") : P(x: 2, name: "two")
  let xs = a > 100 ? [1, 2, 3] : [4, 5]
  print(Str(f) + " " + p.name + " " + Str(len(xs)) + " " + Str(xs[a > 0 ? 1 : 0]))
  print("n=" + (a > 3 ? "big" : "small") + " " + Str(max(a > 3 ? 7 : 8, 2)))
  match safe_div(6, a > 5 ? 0 : 3) {
    ok(q) { print(Str(q)) }
    err(m) { print(m) }
  }
  let w = a > 0 ? a : panic("never")
  var total = 0
  for i in 0..6 { total += i % 2 == 0 ? i : -i }
  print(Str(w) + " " + Str(total))
}
//> 1 2 neg zero pos
//> 10 1
//> 10 3 0
//> 1.5 one 2 5
//> n=big 7
//> 2
//> 5 -3
