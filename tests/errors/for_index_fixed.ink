// the index of `for i, x in xs` cannot be assigned, like the variable of `for i in a..b`
fn main() uses io {
  for i, x in [10, 20] {
    i += 5
    print(Str(i + x))
  }
}
//! E0307@4
