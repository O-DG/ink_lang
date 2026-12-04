struct P { x: Int }
fn p() -> P? { return none }
fn n() -> Int? { return none }
fn main() uses io {
  print(Str(p() == none))
  print(Str(n() == "a"))
  print(Str(n() < 3))
}
//! E0303@5
//! E0300@6
//! E0303@7
