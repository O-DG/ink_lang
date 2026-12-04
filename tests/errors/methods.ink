struct P { x: Int, f: fn(Int) -> Int }
fn inc(n: Int) -> Int { return n + 1 }
fn main() uses io {
  let p = P(x: 1, f: inc)
  let a = p.x()
  let b = p.nothing()
  let c = [1].length()
  let d = "s".inc()
  let e = p.f("no")
  let g = 5.inc(2)
}
//! E0302@5
//! E0200@6
//! E0200@7
//! E0300@8
//! E0300@9
//! E0301@10
