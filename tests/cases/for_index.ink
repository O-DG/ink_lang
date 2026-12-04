// `for i, x in xs`: index and element; sums and searches over arrays.
fn first_long(words: [Str], n: Int) -> Int {
  for i, w in words {
    if len(w) >= n { return i }
  }
  return -1
}

fn main() uses io {
  let words = ["ant", "bison", "cat", "dolphin"]
  var line = ""
  for i, w in words {
    if w == "cat" { continue }
    line += Str(i) + "=" + w + " "
  }
  print(trim(line))
  for i, w in words {
    if i == 2 { break }
    for j, c in bytes(w) {
      if j > 0 { continue }
      print(Str(i) + ":" + Str(j) + ":" + chr(c))
    }
  }
  let empty: [Int] = []
  var seen = 0
  for i, x in empty { seen += i + x + 1 }
  for i, x in [10, 20, 30] { seen += i * x }
  print(Str(first_long(words, 5)) + " " + Str(first_long(words, 9)) + " " + Str(seen))
  print(Str(sum_ints([1, 2, 3])) + " " + Str(sum_ints(empty)) + " " + Str(sum_floats([0.5, 1.5])) + " " + Str(find_int([4, 5, 6], 6)) + " " + Str(find_int(empty, 1)) + " " + Str(find_str(words, "cat")) + " " + Str(find_str(words, "dog")))
}
//> 0=ant 1=bison 3=dolphin
//> 0:0:a
//> 1:0:b
//> 1 -1 80
//> 6 0 2.0 2 -1 2 -1
