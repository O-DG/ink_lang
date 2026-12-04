struct P { x: Int }
fn main() {
  let a = "a" - "b"
  let b = true + false
  let c = 1.5 % 2.0
  let d = P(x: 1) == P(x: 1)
  let e = 1.0 & 2.0
  let f = -"x"
  let g = !5
  let o: Int? = none
  let h = o == none
  let i = 5 ?? 3
  let j = [1, 2] + [3]
  let k = "a" < "b"
}
//! E0303@3
//! E0303@4
//! E0303@5
//! E0303@6
//! E0303@7
//! E0303@8
//! E0300@9
//! E0303@12
//! E0303@13
