// format: values into the places of a template.
fn main() {
  print(format("{} has {} items", ["cart", Str(3)]))
  print("[" + format("{:>6}|{:<6}|{}", ["ab", "cd", "ef"]) + "]")
  print(format("{{literal}} {} 100%", ["x"]) + format("", []) + format("plain", []))
  print(format("{:>3}{:>3}{:>3}", [Str(1), Str(22), Str(4444)]))
  print(format("{}: {}", ["pi", fmt_float(3.14159, 2)]))
}
//> cart has 3 items
//> [    ab|cd    |ef]
//> {literal} x 100%plain
//>   1 224444
//> pi: 3.14
