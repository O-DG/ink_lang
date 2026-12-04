// the two names of `for k, v in m` are a key and a value of the map's types
fn main() {
  let m: Map<Int> = map_new()
  for k, v in m {
    let n: Int = k
    let s: Str = v
  }
  for a, b in 5 { }
}
//! E0300@5
//! E0300@6
//! E0303@8
