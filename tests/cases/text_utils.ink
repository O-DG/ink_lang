// Sorting, case conversion, padding and fixed-point formatting.
struct Entry { name: Str, score: Int }

fn main() uses io {
  let ns = [5, -2, 9, 1, 9, 0, -7]
  sort_ints(ns)
  let parts: [Str] = []
  for n in ns { push(parts, Str(n)) }
  print(join(parts, " "))
  let ws = ["pear", "Apple", "fig", "", "apple", "Fig"]
  sort_strs(ws)
  print(join(ws, ","))
  // sort_by is stable: equal scores keep their order
  let es = [Entry(name: "a", score: 2), Entry(name: "b", score: 1), Entry(name: "c", score: 2), Entry(name: "d", score: 1)]
  sort_by(es, fn(x: Entry, y: Entry) -> Bool { return x.score > y.score })
  let names: [Str] = []
  for e in es { push(names, e.name + Str(e.score)) }
  print(join(names, " "))
  let empty: [Int] = []
  sort_ints(empty)
  let big: [Int] = []
  var v = 12345
  for i in 0..5000 {
    v = (v * 1103515245 + 12345) % 2147483648
    push(big, v % 1000)
  }
  sort_ints(big)
  var ordered = true
  for i in 1..len(big) {
    if big[i - 1] > big[i] { ordered = false }
  }
  print(Str(len(empty)) + " " + Str(ordered) + " " + Str(big[0]) + " " + Str(big[4999]))
  print(to_lower("Hello, WORLD 123 [Z]") + "|" + to_upper("Hello, world 123 {z}") + "|" + to_lower(""))
  print(chr(72) + chr('i') + "|" + repeat_str("ab", 3) + "|" + repeat_str("x", 0) + "|" + pad_left("42", 5, '0') + "|" + pad_left("12345", 3, ' ') + "|" + pad_left("7", 3, ' '))
  print(fmt_float(3.14159, 2) + " " + fmt_float(2.5, 0) + " " + fmt_float(-2.5, 0) + " " + fmt_float(0.125, 2) + " " + fmt_float(1.005, 2) + " " + fmt_float(81.83333333333333, 2))
  print(fmt_float(-0.001, 2) + " " + fmt_float(0.0, 3) + " " + fmt_float(1e21, 1) + " " + fmt_float(123456789.987654321, 4) + " " + fmt_float(5e-324, 3) + " " + fmt_float(0.1, 20))
  print(fmt_float(0.0 / 0.0, 2) + " " + fmt_float(1.0 / 0.0, 2) + " " + fmt_float(-1.0 / 0.0, 0) + " " + fmt_float(999.9996, 3) + " " + fmt_float(0.5, 0) + " " + fmt_float(1.5, 0))
}
//> -7 -2 0 1 5 9 9
//> ,Apple,Fig,apple,fig,pear
//> a2 c2 b1 d1
//> 0 true 0 999
//> hello, world 123 [z]|HELLO, WORLD 123 {Z}|
//> Hi|ababab||00042|12345|  7
//> 3.14 3 -3 0.13 1.00 81.83
//> -0.00 0.000 1000000000000000000000.0 123456789.9877 0.000 0.10000000000000000555
//> nan inf -inf 1000.000 1 2
