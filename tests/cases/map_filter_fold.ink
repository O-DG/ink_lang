fn main() uses io {
  let xs = [1, 2, 3, 4]
  let ys = xs.map(fn(x: Int) -> Int { return x * 2 })
  let evens = filter(ys, fn(x: Int) -> Bool { return x % 4 == 0 })
  let names = map(evens, fn(x: Int) -> Str { return Str(x) })
  print(join(names, ",") + " " + Str(fold(xs, 0, fn(a: Int, x: Int) -> Int { return a + x })))
}
//> 4,8 10
