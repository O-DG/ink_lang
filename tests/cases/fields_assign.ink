// Fields are assignable without `var`; remove_at, find_last, [v; n].
struct S { n: Int, items: [Int], name: Str }
fn bump(s: S) { s.n += 1 }
fn main() uses io {
  let s = S(n: 0, items: [], name: "a")
  bump(s)
  s.items = [1, 2, 3]
  s.name = s.name + "b"
  print(Str(s.n) + " " + Str(remove_at(s.items, 1)) + " " + Str(len(s.items)) + " " + s.name + " " + Str(find_last("a/b/c", "/")) + " " + Str(find_last("abc", "x")) + " " + Str(find_last("aaa", "aa")))
  let rows = [[0; 2]; 2]
  rows[0][0] = 7
  print(Str(rows[1][0]))
}
//> 1 2 2 ab 3 -1 1
//> 7
