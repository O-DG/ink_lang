// lines(s): no empty last line, \r\n handled.
fn main() {
  print(Str(len(lines("a\nb\n"))) + " " + Str(len(lines("a\r\nb"))) + " " + lines("a\r\nb")[0] + "|" + Str(len(lines(""))) + " " + Str(len(lines("\n\n"))) + " " + Str(len(split("a\nb\n", "\n"))))
}
//> 2 2 a|0 2 3
