// Cases from the second adversarial round that must be accepted.
fn map_new() -> Int { return 7 }

fn map_get(n: Int) -> Int { return n + 1 }

fn main() {
  // the program's own map_new / map_get do not get in the way of `{}`, `m[k]` and `for k, v in m`
  let e: Map<Int> = {}
  e["a"] = map_new()
  var line = ""
  for k, v in e { line += k + Str(v) + Str(map_get(v)) }
  print(line + " " + Str(e["a"] ?? 0) + " " + Str(map_len(e)))
  // map / filter / fold may be called for what their function does
  let out: [Int] = []
  map([1, 2], fn(v: Int) -> Int {
    push(out, v * 10)
    return v
  })
  print(Str(len(out)) + " " + Str(out[1]))
}
//> a78 7 1
//> 2 20
