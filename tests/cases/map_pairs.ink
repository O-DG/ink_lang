// `for k, v in m` over a Map (keys sorted) and an IntMap; `for i, x in xs` stays index and element.
struct Stock { items: Map<Int> }

fn build() -> Map<[Str]> {
  let m: Map<[Str]> = map_new()
  m["b"] = ["x", "y"]
  m["a"] = ["z"]
  return m
}

fn main() {
  let m: Map<Int> = map_new()
  m["pear"] = 3
  m["apple"] = 5
  m["fig"] = 0
  var line = ""
  var total = 0
  for name, n in m {
    if n == 0 { continue }
    line += name + "=" + Str(n) + " "
    total += n
  }
  print(trim(line) + " " + Str(total))
  for k, parts in build() { print(k + ":" + join(parts, "")) }
  let im: IntMap<Str> = imap_new()
  im[2] = "two"
  im[1] = "one"
  var sum = 0
  var words = ""
  for id, word in im {
    sum += id
    words += word
  }
  print(Str(sum) + " " + Str(len(words)))
  let s = Stock(items: m)
  for k, v in s.items {
    if v > 4 {
      print("big " + k)
      break
    }
  }
  for i, x in ["p", "q"] { print(Str(i) + x) }
  let empty: Map<Int> = map_new()
  for k, v in empty { print("never " + k + Str(v)) }
  for a, b in m {
    for c, d in m {
      if a == c { total += b * d }
    }
  }
  print(Str(total))
}
//> apple=5 pear=3 8
//> a:z
//> b:xy
//> 3 6
//> big apple
//> 0p
//> 1q
//> 42
