// `??` binds tighter than the other binary operators and is right-associative.
fn pick(n: Int) -> Int? {
  if n > 0 { return some(n) }
  return none
}

fn main() uses io {
  let a = pick(41)
  let b = pick(0)
  print(Str(a ?? 0 + 1) + " " + Str(b ?? 0 + 1) + " " + Str(10 - b ?? 3 * 2))
  print(Str(a ?? -1 == 41) + " " + Str(b ?? -1 == -1) + " " + Str(a ?? 0 > 40 && b ?? 0 < 1))
  print(Str(b ?? a ?? 7) + " " + Str(b ?? b ?? 7) + " " + Str(b ?? (1 + 2)))
  let m: Map<Int> = map_new()
  map_set(m, "k", 5)
  assert(map_get(m, "k") ?? 0 == 5, "found")
  assert(map_get(m, "missing") ?? -1 == -1, "default")
  print("x" + Str(map_get(m, "k") ?? 0) + "y" + Str(pick(-1) ?? 9 * 2))
  // `??` with the left side in a longer expression still needs the optional there
  var total = 0
  for k in ["k", "z"] { total += map_get(m, k) ?? 100 }
  print(Str(total))
}
//> 42 1 4
//> true true true
//> 41 7 3
//> x5y18
//> 105
