// Type-checker review: generics may not create T?? through `??` (which
// expected an optional of the optional result), and the reference checker
// must not leak a scope after a bad loop variable.
struct Box<T> { v: T }
fn mk<T>(x: T) -> Box<T> { return Box(v: x) }
fn un<T>(b: Box<T>) -> T { return b.v }
fn main() {
  let o: Int? = un(mk(none)) ?? some(5)
  let xs = [1]
  if true {
    let y = 1
    for xs in xs { }
  }
  let y = 2
}
//! E0318@8
//! E0202@12
