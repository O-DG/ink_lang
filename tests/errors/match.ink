enum Shape { Circle(Float), Rect(Float, Float), Empty }
enum Other { A }
fn f(s: Shape, o: Int?) -> Int {
  match s {
    Shape.Circle(r) { return 1 }
  }
  match s {
    Shape.Circle(r) { return 1 }
    Shape.Circle(q) { return 1 }
    _ { return 2 }
  }
  match s {
    _ { return 2 }
    Shape.Empty { return 1 }
  }
  match s {
    Shape.Rect(w) { return 1 }
    _ { return 2 }
  }
  match s {
    Shape.Square { return 1 }
    _ { return 2 }
  }
  match s {
    Other.A { return 1 }
    _ { return 2 }
  }
  match o {
    some(v) { return v }
  }
  match 5 {
    _ { return 1 }
  }
  return 0
}
//! E0308@4
//! E0309@9
//! E0309@14
//! E0301@17
//! E0205@21
//! E0300@25
//! E0308@28
//! E0303@31
