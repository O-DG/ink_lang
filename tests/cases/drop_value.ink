// A call may stand alone and drop its value; the call is still made.
struct Box { var n: Int, items: [Str] }

fn add(b: Box, s: Str) -> Int {
  push(b.items, s)
  b.n += 1
  return b.n
}

fn name(b: Box) -> Str {
  b.n += 10
  return "box"
}

fn save(b: Box) -> Bool! {
  if b.n > 100 { return err("full") }
  b.n += 100
  return ok(true)
}

fn run(b: Box) -> Int! {
  try save(b)
  add(b, "z")
  return ok(b.n)
}

fn main() uses io {
  let b = Box(n: 0, items: [])
  add(b, "a")
  add(b, "b")
  name(b)
  pop(b.items)
  let m: Map<Int> = map_new()
  map_set(m, "k", 1)
  map_remove(m, "k")
  map_remove(m, "missing")
  print(Str(b.n) + " " + Str(len(b.items)) + " " + Str(map_len(m)))
  match run(b) {
    ok(n) { print(Str(n)) }
    err(e) { print(e) }
  }
  match run(b) {
    ok(n) { print(Str(n)) }
    err(e) { print(e) }
  }
  print(join(reverse(["a", "b", "c"]), "") + " " + Str(len(reverse(b.items))) + " " + Str(is_digit('7')) + Str(is_digit('x')) + Str(is_alpha('x')) + Str(is_alnum('_')) + Str(is_upper('Q')) + Str(is_lower('Q')) + Str(is_space(' ')) + Str(is_space('\n')))
}
//> 12 1 0
//> 113
//> full
//> cba 2 truefalsetruefalsetruefalsetruetrue
