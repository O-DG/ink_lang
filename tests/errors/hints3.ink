fn main() uses io, fs {
  let xs = [1, 2]
  write_file("a.txt", "x")
  print(Str(xs.reduce(0)))
  println("x")
}
//! E0305@3
//! E0200@4
//! E0200@5
