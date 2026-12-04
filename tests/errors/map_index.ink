fn main() uses io {
  let m: Map<Int> = map_new()
  m["a"] += 1
  m[3] = 1
  m["b"] = "x"
  let n: Int = m["a"]
  print(Str(n))
}
//! E0303@3
//! E0300@4
//! E0300@5
//! E0300@6
