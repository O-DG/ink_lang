// `< <= > >=` on strings (byte order, a prefix first) and concat for arrays.
struct Item { word: Str, count: Int }

fn b(x: Bool) -> Str { return x ? "T" : "F" }

fn main() uses io {
  print(b("a" < "b") + b("b" < "a") + b("ab" < "abc") + b("abc" < "ab") + b("" < "a") + b("a" < "a"))
  print(b("a" <= "a") + b("b" <= "a") + b("b" > "a") + b("a" > "a") + b("a" >= "a") + b("Z" < "a") + b("10" < "9"))
  let items = [Item(word: "pear", count: 2), Item(word: "apple", count: 2), Item(word: "fig", count: 5)]
  sort_by(items, fn(x: Item, y: Item) -> Bool { return x.count != y.count ? x.count > y.count : x.word < y.word })
  var line = ""
  for it in items { line += it.word + " " }
  print(trim(line))
  let words = ["delta", "alpha", "charlie", "bravo"]
  sort_by(words, fn(x: Str, y: Str) -> Bool { return x < y })
  print(join(words, ","))
  let both = concat([1, 2], [3])
  let none_left: [Str] = []
  print(Str(len(both)) + " " + Str(both[2]) + " " + join(concat(none_left, ["x", "y"]), "") + " " + Str(len(concat(none_left, none_left))))
  let name = "m" + "n"
  if name >= "mn" && name < "mo" { print("in range") }
}
//> TFTFTF
//> TFTFTTT
//> fig apple pear
//> alpha,bravo,charlie,delta
//> 3 3 xy 0
//> in range
