// A large Map: growth, replacement, removal, and keys in sorted order.
fn key(i: Int) -> Str { return "k" + Str((i * 7919) % 20011) + "-" + Str(i % 13) }

fn main() uses io {
  let m: Map<Int> = map_new()
  print(Str(map_len(m)) + " " + Str(map_has(m, "x")) + " " + Str(map_remove(m, "x")) + " " + Str(len(map_keys(m))))
  for i in 0..20000 { map_set(m, key(i), i) }
  print(Str(map_len(m)))
  for i in 0..20000 {
    if i % 2 == 0 { map_set(m, key(i), i * 10) }
  }
  print(Str(map_len(m)) + " " + Str(map_get(m, key(4)) ?? -1) + " " + Str(map_get(m, key(5)) ?? -1) + " " + Str(map_get(m, "missing") ?? -1))
  var removed = 0
  for i in 0..20000 {
    if i % 3 == 0 && map_remove(m, key(i)) { removed += 1 }
  }
  print(Str(removed) + " " + Str(map_len(m)) + " " + Str(map_has(m, key(3))) + " " + Str(map_has(m, key(4))) + " " + Str(map_remove(m, key(3))))
  let keys = map_keys(m)
  var sorted = true
  var sum = 0
  for i in 0..len(keys) {
    if i > 0 && compare(keys[i - 1], keys[i]) >= 0 { sorted = false }
    sum += unwrap(map_get(m, keys[i]))
  }
  print(Str(len(keys)) + " " + Str(sorted) + " " + Str(sum) + " " + keys[0] + " " + keys[len(keys) - 1])
  // a map that empties and fills again
  for k in keys { let _ = map_remove(m, k) }
  print(Str(map_len(m)) + " " + Str(len(map_keys(m))))
  map_set(m, "again", 1)
  map_set(m, "", 2)
  print(Str(map_len(m)) + " " + Str(map_get(m, "") ?? -1) + " " + join(map_keys(m), ","))
}
//> 0 false false 0
//> 20000
//> 20000 40 5 -1
//> 6667 13333 false true false
//> 13333 true 733206673 k1-4 k9999-2
//> 0 0
//> 2 2 ,again
