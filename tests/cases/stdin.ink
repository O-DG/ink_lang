//< first line
//< 42
//< last
fn main() uses io {
  var n = 0
  while true {
    match read_line() {
      some(line) {
        n += 1
        print(Str(n) + ": " + line + " (" + Str(parse_int(line) ?? 0) + ")")
      }
      none { break }
    }
  }
  print("lines: " + Str(n))
}
//> 1: first line (0)
//> 2: 42 (42)
//> 3: last (0)
//> lines: 3
