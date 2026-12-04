// Map literals: {"key": value, ...}, {int: value, ...}, {}.
struct Config { names: Map<Str>, levels: IntMap<Str> }

fn total(m: Map<Int>) -> Int {
  var t = 0
  for k, v in m { t += v }
  return t
}

fn main() {
  let m = {"pear": 3, "apple": 5, "fig": 1}
  print(Str(m["apple"] ?? 0) + " " + Str(map_len(m)) + " " + join(map_keys(m), ",") + " " + Str(total(m)))
  let im = {1: "one", 2: "two", -3: "minus three"}
  print((im[2] ?? "?") + " " + (im[-3] ?? "?") + " " + Str(imap_len(im)))
  let empty: Map<Int> = {}
  print(Str(map_len(empty)) + " " + Str(total({"a": 1, "b": 2,})) + " " + Str(total({})))
  let c = Config(names: {"x": "ex"}, levels: {0: "debug", 1: "info"})
  print((c.names["x"] ?? "") + " " + (c.levels[1] ?? ""))
  let nested = {"evens": [2, 4], "odds": [1, 3, 5]}
  let key = "k" + "1"
  let computed = {key: 1 + 2, "k2": m["fig"] ?? 0, "dup": 1, "dup": 9}
  print(Str(len(nested["odds"] ?? [])) + " " + Str(computed["k1"] ?? 0) + " " + Str(computed["k2"] ?? 0) + " " + Str(computed["dup"] ?? 0) + " " + Str(map_len(computed)))
  let pick = map_len(m) > 2 ? {"big": true} : {"small": true}
  print(join(map_keys(pick), ""))
}
//> 5 3 apple,fig,pear 9
//> two minus three 3
//> 0 3 0
//> ex info
//> 3 3 1 9 3
//> big
