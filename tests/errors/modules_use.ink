import "lib/m.ink" as m
fn main() {
  let a = make(1)
  let b = m.nothing(1)
  let c: Item = m.make(1)
  let d: m.Missing = m.make(1)
  let e = m.make("x")
  let f = m.show(m.make(1))
  let g = m.Item(1)
  let m2 = m
}
//! E0200@3
//! E0200@4
//! E0203@5
//! E0203@6
//! E0300@7
//! E0315@9
//! E0200@10
