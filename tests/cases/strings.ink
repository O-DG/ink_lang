const GREETING: Str = "hi"
fn main() uses io {
  let a = "foo"
  let b = a + "bar"
  print(b)
  print(Str(len(b)))
  print(Str(b == "foobar"))
  print(Str(b != "foobar"))
  print(Str(b[0]))
  print(substr(b, 1, 4))
  print(from_bytes([72, 105]))
  print(Str(len(bytes("héllo"))))
  print(join(["a", "b", "c"], ", "))
  print(join(["solo"], "-") + join([""], "x"))
  print("tab\there \"quoted\" \\ \x41 \u{1F600} 한글")
  print(Str(find("hello world", "o w", 0)))
  print(Str(find("hello", "z", 0)))
  print(GREETING + "!")
  var s = ""
  for i in 0..5 { s += Str(i) }
  print(s)
  write("no newline")
  write("\n")
  print(Str(parse_int("12345") ?? -1))
  print(Str(parse_int("-9223372036854775808") ?? -1))
  print(Str(parse_int("9223372036854775808") ?? -1))
  print(Str(parse_int("12a") ?? -1))
  print(Str(parse_int("") ?? -1))
  print(Str(true) + Str(false))
}
//> foobar
//> 6
//> true
//> false
//> 102
//> oob
//> Hi
//> 6
//> a, b, c
//> solo
//> tab	here "quoted" \ A 😀 한글
//> 4
//> -1
//> hi!
//> 01234
//> no newline
//> 12345
//> -9223372036854775808
//> -1
//> -1
//> -1
//> truefalse
