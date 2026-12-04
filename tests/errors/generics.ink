struct Box<T> { value: T }
enum Opt<T> { Nothing, Just(T) }
fn id<T>(x: T) -> T { return x }
fn make<T>() -> [T] {
  let out: [T] = []
  return out
}
fn add<T>(a: T, b: T) -> T { return a + b }
fn bad_body<T>(x: T) -> T { return undefined_name }
pub fn exported<T>(x: T) -> T { return x }
fn main() {
  let a: Box = Box(value: 1)
  let b: Box<Int, Int> = Box(value: 1)
  let c: Int<Str> = 1
  let d = make()
  let e = Opt.Nothing
  let f: Box<Str> = Box(value: 1)
  let g = id
  let h = add(true, false)
  let i = add(1, "x")
  let j = bad_body(1)
  let k = bad_body("s")
  let ok1: [Int] = make()
  let ok2 = add(1, 2)
  let ok3: Opt<Int> = Opt.Nothing
  match ok3 {
    Box.Just(v) { }
    _ { }
  }
}
//! E0303@8
//! E0200@9
//! E0311@10
//! E0301@12
//! E0301@13
//! E0301@14
//! E0318@15
//! E0318@16
//! E0300@17
//! E0318@18
//! E0300@20
//! E0300@27
