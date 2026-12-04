struct P { x: Int, y: Int }
enum E { A(Int), B }
fn add(a: Int, b: Int) -> Int { return a + b }
fn main() {
  let a = add(1)
  let b = add(1, 2, 3)
  let c = add(a: 1, b: 2)
  let p = P(1, 2)
  let q = P(y: 1, x: 2)
  let r = P(x: 1)
  let e1 = E.A
  let e2 = E.B(1)
  let e3 = E.C
  let n = len(5)
  let m = p.z
  let k = p.len
  let v = a.foo()
  let w = Int("5")
  let u = __str_new(5)
  let t = add
  main()
}
//! E0301@5
//! E0301@6
//! E0315@7
//! E0315@8
//! E0315@9
//! E0301@10
//! E0301@11
//! E0301@12
//! E0205@13
//! E0303@14
//! E0303@18
//! E0206@19
//! E0302@21
