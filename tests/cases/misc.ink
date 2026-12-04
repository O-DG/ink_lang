// Assorted edge cases across features.
struct Log { var text: Str, var flags: [Bool], var last: Int! }
enum Tree { Leaf(Int), Branch([Tree]) }

fn sum_tree(t: Tree) -> Int {
  match t {
    Tree.Leaf(v) { return v }
    Tree.Branch(kids) {
      var s = 0
      for k in kids { s += sum_tree(k) }
      return s
    }
  }
}

fn maybe(n: Int) -> Int!? {
  if n < 0 { return none }
  if n == 0 { return some(err("zero")) }
  return some(ok(n))
}

fn show(x: Int!?) -> Str {
  match x {
    none { return "none" }
    some(r) {
      match r {
        ok(v) { return "ok " + Str(v) }
        err(e) { return "err " + e }
      }
    }
  }
}

fn count(xs: [Int]) -> Int { return len(xs) }

fn main() uses io {
  print(Str(-2 * 3) + " " + Str(5 - -1) + " " + Str(-(2 + 3)) + " " + Str(2 - 3 - 4) + " " + Str(100 / 10 / 5))
  let x: Int!= ok(7)
  print(Str(unwrap(x)))
  let lg = Log(text: "a", flags: [true], last: err("nothing yet"))
  lg.text += "b"
  lg.text = lg.text + "c"
  push(lg.flags, false)
  push(lg.flags, true)
  lg.last = ok(len(lg.flags))
  print(lg.text + " " + Str(pop(lg.flags)) + " " + Str(lg.flags[1]) + " " + Str(len(lg.flags)) + " " + Str(unwrap(lg.last)))
  let t = Tree.Branch([Tree.Leaf(1), Tree.Branch([Tree.Leaf(2), Tree.Leaf(3)]), Tree.Branch([])])
  print(Str(sum_tree(t)))
  print(show(maybe(-1)) + ", " + show(maybe(0)) + ", " + show(maybe(5)))
  let count = count([1, 2, 3])          // a local may share a function's name
  print(Str(count))
  let rows = [[1, 2, 3], [4, 5], []]
  var cells = 0
  for row in rows {
    for cell in row { cells += cell }
  }
  print(Str(cells))
  let big = [0; 3]
  big[0] = 9223372036854775807
  big[1] = big[0] -% 1 +% 2
  print(Str(big[1]) + " " + Str(big[0] >> 62) + " " + Str(1 << 62))
  var f = 0.5
  f += 0.25
  f *= 4.0
  f -= 1.0
  f /= 4.0
  print(Str(f) + " " + Str(1e15) + " " + Str(123456.789e3) + " " + Str(-1.5e-10))
  var m = 17
  m %= 5
  m *= 6
  m /= 4
  m -= 10
  print(Str(m))
  print(Str("" == "") + Str("a" == "b") + Str("abc" != "abd") + Str(len("")))
}
//> -6 6 -5 -5 2
//> 7
//> abc true false 2 3
//> 6
//> none, err zero, ok 5
//> 3
//> 15
//> -9223372036854775808 1 4611686018427387904
//> 0.5 1000000000000000.0 123456789.0 -1.5e-10
//> -7
//> truefalsetrue0
