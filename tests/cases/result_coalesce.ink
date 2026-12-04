// `result ?? default`: the value, or the default if the result is an error.
struct Expense { name: Str, amount: Float }

struct Count { n: Int }

fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd") }
  return ok(n / 2)
}

fn parse(line: Str) -> Expense! {
  let parts = split(line, ",")
  if len(parts) != 2 { return err("bad line") }
  return ok(Expense(name: parts[0], amount: parse_float(parts[1]) ?? 0.0))
}

fn costly(c: Count) -> Int {
  c.n += 1
  return -1
}

fn main() {
  print(Str(half(8) ?? -1) + " " + Str(half(7) ?? -1) + " " + Str(half(7) ?? half(6) ?? -2) + " " + Str(half(8) ?? -1 == 4))
  let e = parse("tea,2.5") ?? Expense(name: "", amount: 0.0)
  let f = parse("broken") ?? Expense(name: "none", amount: 0.0)
  print(e.name + " " + Str(e.amount) + " " + f.name)
  let c = Count(n: 0)
  let a = half(4) ?? costly(c)
  let b = half(5) ?? costly(c)
  print(Str(a) + " " + Str(b) + " " + Str(c.n))
  let text = read_file("no_such_file_here.txt") ?? "(empty)"
  let v = half(2) ?? panic("not reached")
  print(text + " " + Str(v) + " " + Str(len(split("a b", " ")) > (half(3) ?? 0)))
}
//> 4 -1 3 true
//> tea 2.5 none
//> 2 -1 1
//> (empty) 1 true
