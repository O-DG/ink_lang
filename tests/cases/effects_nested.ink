// A function with fewer effects may be used where one with more is expected,
// also inside an optional, a result or a repeated array (section 7).
fn quiet(x: Int) -> Int { return x + 1 }
fn loud(x: Int) -> Int uses io {
  print("loud " + Str(x))
  return x * 2
}

fn apply_opt(f: (fn(Int) -> Int uses io)?, x: Int) -> Int uses io {
  match f {
    some(g) { return g(x) }
    none { return x }
  }
}

fn pick(use_quiet: Bool) -> (fn(Int) -> Int uses io)! {
  if use_quiet { return ok(quiet) }
  return ok(loud)
}

fn main() uses io {
  print(Str(apply_opt(some(quiet), 1)))
  print(Str(apply_opt(some(loud), 2)))
  let hs: [fn(Int) -> Int uses io] = [quiet; 2]
  push(hs, loud)
  var total = 0
  for h in hs { total += h(10) }
  print(Str(total))
  match pick(true) {
    ok(f) { print(Str(f(41))) }
    err(e) { print(e) }
  }
}
//> 2
//> loud 2
//> 4
//> loud 10
//> 42
//> 42
