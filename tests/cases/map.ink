// The built-in ordered Map<V>.
struct User { name: Str, var visits: Int }

fn word_counts(text: Str) -> Map<Int> {
  let counts: Map<Int> = map_new()
  for w in split(text, " ") {
    if len(w) > 0 { map_set(counts, w, (map_get(counts, w) ?? 0) + 1) }
  }
  return counts
}

// Checks the AVL invariants by brute force: inserting n sorted keys must keep
// lookups working and keys sorted.
fn stress(n: Int) -> Int {
  let m: Map<Int> = map_new()
  for i in 0..n { map_set(m, "k" + Str(i), i) }
  var sum = 0
  for i in 0..n { sum += map_get(m, "k" + Str(i)) ?? -1000000 }
  var removed = 0
  for i in 0..n {
    if i % 3 == 0 && map_remove(m, "k" + Str(i)) { removed += 1 }
  }
  let keys = map_keys(m)
  var sorted = true
  for i in 1..len(keys) {
    if compare(keys[i - 1], keys[i]) >= 0 { sorted = false }
  }
  assert(sorted, "keys must be sorted")
  assert(map_len(m) == n - removed, "count must match")
  assert(!map_has(m, "k0") && map_has(m, "k1"), "membership")
  return sum + removed
}

fn main() uses io {
  let counts = word_counts("the quick brown fox jumps over the lazy dog the end")
  let parts: [Str] = []
  for k in map_keys(counts) { push(parts, k + "=" + Str(unwrap(map_get(counts, k)))) }
  print(join(parts, " "))
  print(Str(map_len(counts)) + " " + Str(map_has(counts, "fox")) + " " + Str(map_has(counts, "cat")))
  print(Str(map_remove(counts, "the")) + " " + Str(map_remove(counts, "the")) + " " + Str(map_len(counts)))
  let users: Map<User> = map_new()
  map_set(users, "kim", User(name: "Kim", visits: 1))
  match map_get(users, "kim") {
    some(u) { u.visits += 41 }
    none { }
  }
  print(unwrap(map_get(users, "kim")).name + " " + Str(unwrap(map_get(users, "kim")).visits))
  let names: Map<Str> = map_new()
  map_set(names, "b", "second")
  map_set(names, "a", "first")
  print(join(map_keys(names), ",") + " " + (map_get(names, "a") ?? "?") + " " + (map_get(names, "zz") ?? "?"))
  print(Str(stress(2000)))
}
//> brown=1 dog=1 end=1 fox=1 jumps=1 lazy=1 over=1 quick=1 the=3
//> 9 true false
//> true false 8
//> Kim 42
//> a,b first ?
//> 1999667
