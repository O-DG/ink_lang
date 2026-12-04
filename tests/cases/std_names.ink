// Local variables may have the names of standard functions, also generic ones;
// is_some, is_none and swap.
fn main() uses io {
  let is_none = false
  let map = 3
  let fold = "f"
  var filter = 1.5
  filter = filter + 1.0
  print(Str(is_none) + " " + Str(map) + " " + fold + " " + Str(filter))
  let o: Int? = some(4)
  let nothing: Str? = none
  print(Str(is_some(o)) + " " + Str(is_some(nothing)) + " " + Str(is_none(nothing)))
  let xs = ["a", "b", "c"]
  swap(xs, 0, 2)
  print(join(xs, ""))
}
//> false 3 f 2.5
//> true false true
//> cba
