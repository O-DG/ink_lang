// trim_left, trim_right and char_count.
fn main() uses io {
  print("[" + trim_left("  a b \t") + "][" + trim_right("  a b \t\n") + "][" + trim_right("   ") + "][" + trim_left("") + "]")
  print(Str(char_count("abc")) + " " + Str(char_count("한글 ok")) + " " + Str(len("한글 ok")) + " " + Str(char_count("")))
}
//> [a b 	][  a b][][]
//> 3 5 9 0
