// pad_right, contains, replace, slice, to_hex and file_exists.
fn main() uses io, fs {
  print("[" + pad_right("ab", 5, '.') + "][" + pad_right("abcdef", 3, '.') + "]")
  print(Str(contains("hello world", "o w")) + " " + Str(contains("hello", "xyz")) + " " + Str(contains("abc", "")))
  print(replace("a,b,,c", ",", "; ") + "|" + replace("aaa", "aa", "b") + "|" + replace("none here", "x", "y") + "|" + replace("tab\there", "\t", "\\t"))
  let xs = [10, 20, 30, 40, 50]
  let mid = slice(xs, 1, 4)
  let none_of: [Int] = slice(xs, 2, 2)
  let words = slice(["a", "b", "c"], 1, 3)
  print(Str(len(mid)) + " " + Str(mid[0]) + " " + Str(mid[2]) + " " + Str(len(none_of)) + " " + join(words, ""))
  print(to_hex(0) + " " + to_hex(255) + " " + to_hex(4096) + " " + to_hex(9223372036854775807) + " " + to_hex(-1) + " " + to_hex(-9223372036854775807 - 1))
  print(Str(file_exists("ink-surely-missing-file.txt")) + " " + Str(file_exists("")) + " " + Str(file_exists("../outside.txt")))
}
//> [ab...][abcdef]
//> true false true
//> a; b; ; c|ba|none here|tab\there
//> 3 20 40 0 bc
//> 0 ff 1000 7fffffffffffffff ffffffffffffffff 8000000000000000
//> false false false
