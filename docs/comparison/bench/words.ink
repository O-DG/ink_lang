// 2,000,000 pseudo-random words from a vocabulary of 5000, counted in a map
fn main() uses io {
  let counts: Map<Int> = map_new()
  var x = 42
  for i in 0..2000000 {
    x = x * 48271 % 2147483647
    let w = "w" + Str(x % 5000)
    map_set(counts, w, (map_get(counts, w) ?? 0) + 1)
  }
  var most = 0
  for k in map_keys(counts) { most = max(most, map_get(counts, k) ?? 0) }
  print(Str(map_len(counts)) + " " + Str(most))
}
