// Network handles cannot be forged or inspected by user code (eighth review).
fn forge() uses net {
  let c = NetConn(id: 0)
  let m: Map<Int> = Map(root: none, count: 0)
}
fn peek(c: NetConn) -> Int { return c.id }
fn main() { }
//! E0206@3
//! E0206@4
//! E0204@6
