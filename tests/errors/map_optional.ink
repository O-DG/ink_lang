// Map values cannot be optional: reported at the type, not inside the prelude.
fn main() uses io {
  let m: Map<Int?> = map_new()
  print(Str(map_len(m)))
}
//! E0312@3
