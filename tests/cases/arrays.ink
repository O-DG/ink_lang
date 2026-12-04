struct P { x: Int }
fn sum(xs: [Int]) -> Int {
  var t = 0
  for x in xs { t += x }
  return t
}
fn main() uses io {
  let a = [3, 1, 2]
  print(Str(len(a)) + " " + Str(a[0]) + " " + Str(sum(a)))
  a[1] = 10
  a[2] += 5
  print(Str(sum(a)))
  let e: [Int] = []
  for i in 0..100 { push(e, i * i) }
  print(Str(len(e)) + " " + Str(e[99]) + " " + Str(sum(e)))
  print(Str(pop(e)) + " " + Str(len(e)))
  let z = [0; 5]
  z[4] = 7
  print(Str(sum(z)) + " " + Str(len(z)))
  let grid = [[1, 2], [3, 4]]
  grid[1][0] = 30
  print(Str(grid[1][0] + grid[0][1]))
  let names = ["x", "y"]
  push(names, "z")
  print(join(names, ""))
  let fs = [1.5, 2.5]
  print(Str(fs[0] + fs[1]))
  let bs = [true, false]
  print(Str(bs[1]))
  let ps = [P(x: 1), P(x: 2)]
  var acc = 0
  for p in ps { acc += p.x }
  print(Str(acc))
  // nested for-in re-entry
  var n = 0
  for i in 0..3 {
    for v in a { n += 1 }
  }
  print(Str(n))
  // growing while iterating is safe (length is re-read)
  let g = [1]
  for v in g {
    if len(g) < 4 { push(g, v + 1) }
  }
  print(Str(len(g)))
}
//> 3 3 6
//> 20
//> 100 9801 328350
//> 9801 99
//> 7 5
//> 32
//> xyz
//> 4.0
//> false
//> 3
//> 9
//> 4
