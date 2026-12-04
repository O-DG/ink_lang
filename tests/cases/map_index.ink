// m[k], m[k] = v and `for k in m` on Map and IntMap.
struct Stock { items: Map<Int>, names: IntMap<Str> }

fn count_words(text: Str) -> Map<Int> {
  let m: Map<Int> = map_new()
  for w in split(text, " ") { m[w] = (m[w] ?? 0) + 1 }
  return m
}

fn main() uses io {
  let m: Map<Int> = map_new()
  m["a"] = 1
  m["b"] = m["a"] ?? 0
  m["a"] = 5
  print(Str(m["a"] ?? -1) + " " + Str(m["b"] ?? -1) + " " + Str(m["zz"] ?? -1) + " " + Str(m["a"] == 5) + " " + Str(m["zz"] == none))
  var line = ""
  for k in m { line += k + "=" + Str(unwrap(m[k])) + " " }
  print(trim(line))
  let c = count_words("to be or not to be")
  var out = ""
  for w in c { out += w + ":" + Str(c[w] ?? 0) + " " }
  print(trim(out))
  let im: IntMap<Str> = imap_new()
  im[7] = "seven"
  im[-2] = "minus two"
  print((im[7] ?? "?") + " " + (im[8] ?? "?") + " " + Str(imap_len(im)))
  var total = 0
  for k in im { total += k }
  print(Str(total))
  let s = Stock(items: map_new(), names: imap_new())
  s.items["nut"] = 3
  s.names[1] = "one"
  match s.items["nut"] {
    some(n) { print("nut " + Str(n)) }
    none { print("no nut") }
  }
  for i, k in map_keys(s.items) { print(Str(i) + " " + k + " " + (s.names[1] ?? "")) }
  let nested: Map<[Int]> = map_new()
  nested["x"] = [1, 2]
  push(unwrap(nested["x"]), 3)
  print(Str(len(nested["x"] ?? [])))
}
//> 5 1 -1 true true
//> a=5 b=1
//> be:2 not:1 or:1 to:2
//> seven ? 2
//> 5
//> nut 3
//> 0 nut one
//> 3
