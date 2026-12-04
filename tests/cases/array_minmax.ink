// max / min over arrays and sort_floats.
fn main() {
  let none_here: [Int] = []
  let fs = [2.5, -1.0, 9.25]
  sort_floats(fs)
  print(Str(max_ints([3, 9, 2]) ?? 0) + " " + Str(min_ints([3, 9, 2]) ?? 0) + " " + Str(is_none(max_ints(none_here))) + " " + Str(max_floats(fs) ?? 0.0) + " " + Str(min_floats(fs) ?? 0.0) + " " + Str(fs[0]) + " " + Str(fs[2]))
}
//> 9 2 true 9.25 -1.0 -1.0 9.25
