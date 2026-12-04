// Local variables named like the standard map functions do not take their place in map syntax.
fn main() {
  let map_get = fn(x: Map<Int>, k: Str) -> Int? { return some(99) }
  let map_set = fn(x: Map<Int>, k: Str, v: Int) { }
  let map_keys = fn(x: Map<Int>) -> [Str] { return ["nope", "nope2"] }
  let map_new = fn() -> Map<Int> { return {"q": 7} }
  let m: Map<Int> = {}
  m["a"] = 1
  var n = 0
  for k in m { n += 1 }
  var pairs = 0
  for k, v in m { pairs += v }
  print(Str(n) + " " + Str(pairs) + " " + Str(m["a"] ?? 0) + " " + Str(m["q"] ?? 0) + " " + Str(map_get(m, "a") ?? 0) + " " + Str(len(map_keys(m))) + " " + Str(map_len(map_new())))
}
//> 1 1 1 0 99 2 1
