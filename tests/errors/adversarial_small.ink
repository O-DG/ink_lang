// `??` on a result that holds an optional; values of pure calls dropped
struct P { x: Int }
fn ro(k: Int) -> Int?! { return ok(some(k)) }
fn main() uses io {
  let a: Int? = ro(0) ?? some(1)
  let x = 2.5
  sqrt(x)
  Str(x)
  Int(x)
  P(x: 1)
  {"a": 1}
  print(Str(a ?? 0))
}
//! E0303@5
//! E0305@7
//! E0305@8
//! E0305@9
//! E0305@10
//! E0305@11
