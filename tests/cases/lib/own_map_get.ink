// A module with functions named like the standard map functions: inside it,
// `m[k]`, `{}`, `m[k] = v` and `for k, v in m` still mean the standard ones.
struct Box { n: Int }

fn map_get(m: Map<Int>, k: Str) -> Int? { return none }

fn map_new() -> Box { return Box(n: 0) }

fn total() -> Int {
  let s: Map<Int> = {"a": 5, "b": 6}
  let e: Map<Int> = {}
  e["c"] = 7
  var t = 0
  for k, v in s { t += v }
  return t * 100 + (s["a"] ?? 0) * 10 + (e["c"] ?? 0) - 7 + map_new().n
}
