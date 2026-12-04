// Generic types are checked even when they are never used.
struct Bad<T> { x: Nope, y: T?? }
enum Worse<T> {
  A(Missing<Int>)
  B(T)
}
struct Fine<T> { v: T, w: [T]? }
fn main() { }
//! E0203@2
//! E0312@2
//! E0301@4
