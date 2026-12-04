// IntMap<V>: a map with Int keys.
fn main() uses io {
  let m: IntMap<Str> = imap_new()
  print(Str(imap_len(m)) + " " + Str(imap_has(m, 1)) + " " + Str(imap_remove(m, 1)) + " " + Str(len(imap_keys(m))) + " " + (imap_get(m, 1) ?? "-"))
  imap_set(m, 7, "seven")
  imap_set(m, -3, "minus three")
  imap_set(m, 9223372036854775807, "max")
  imap_set(m, 7, "SEVEN")
  print(Str(imap_len(m)) + " " + (imap_get(m, 7) ?? "-") + " " + (imap_get(m, -3) ?? "-") + " " + (imap_get(m, 8) ?? "-") + " " + (imap_get(m, 9223372036854775807) ?? "-"))
  let big: IntMap<Int> = imap_new()
  for i in 0..20000 { imap_set(big, i * 7919 - 50000, i) }
  var sum = 0
  for i in 0..20000 { sum += imap_get(big, i * 7919 - 50000) ?? -1 }
  var removed = 0
  for i in 0..20000 {
    if i % 4 == 0 && imap_remove(big, i * 7919 - 50000) { removed += 1 }
  }
  let keys = imap_keys(big)
  var ascending = true
  for i in 1..len(keys) {
    if keys[i - 1] >= keys[i] { ascending = false }
  }
  print(Str(sum) + " " + Str(removed) + " " + Str(imap_len(big)) + " " + Str(len(keys)) + " " + Str(ascending) + " " + Str(keys[0]) + " " + Str(imap_has(big, -50000)) + " " + Str(imap_has(big, 7919 - 50000)))
}
//> 0 false false 0 -
//> 3 SEVEN minus three - max
//> 199990000 5000 15000 15000 true -42081 false true
