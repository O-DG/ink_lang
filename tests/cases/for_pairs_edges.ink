// `for k, v in m` when the body removes keys; the index of `for i, x` in a closure; `_` for a part.
fn main() {
  let m = {"a": 1, "b": 2, "c": 3}
  var seen = ""
  for k, v in m {
    map_remove(m, "b")
    m["z"] = 9
    seen += k + "=" + Str(v) + " "
  }
  print(trim(seen) + " | " + join(map_keys(m), ","))
  let fs: [fn() -> Int] = []
  for i, x in [10, 20, 30] { push(fs, fn() -> Int { return i * 1000 + x }) }
  var line = ""
  for f in fs { line += Str(f()) + " " }
  print(trim(line))
  var total = 0
  for _, v in m { total += v }
  var count = 0
  for k, _ in m { count += len(k) }
  for _, x in [5, 6] { total += x }
  for i, _ in [7, 8, 9] { count += i }
  print(Str(total) + " " + Str(count))
  let im = {1: "one", 2: "two"}
  var words = ""
  for id, word in im {
    imap_remove(im, 2)
    words += Str(id) + word
  }
  print(words)
}
//> a=1 c=3 | a,c,z
//> 10 1020 2030
//> 24 6
//> 1one
