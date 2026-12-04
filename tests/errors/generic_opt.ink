struct Stack<T> { items: [T] }
fn take<T>(s: Stack<T>) -> T? {
  if len(s.items) == 0 { return none }
  return some(pop(s.items))
}
fn main() uses io {
  let s: Stack<Int?> = Stack(items: [some(1)])
  let v = take(s)
}
//! E0312@2
