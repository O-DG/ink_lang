fn fib(n: Int) -> Int {
  if n < 2 { return n }
  return fib(n - 1) + fib(n - 2)
}
fn classify(n: Int) -> Str {
  if n < 0 { return "neg" } else if n == 0 { return "zero" } else { return "pos" }
}
fn collatz(start: Int) -> Int {
  var n = start
  var steps = 0
  while n != 1 {
    if n % 2 == 0 { n = n / 2 } else { n = 3 * n + 1 }
    steps += 1
  }
  return steps
}
fn main() uses io {
  print(Str(fib(20)))
  print(classify(-5) + classify(0) + classify(5))
  print(Str(collatz(27)))
  var total = 0
  for i in 0..10 {
    if i == 3 { continue }
    if i == 8 { break }
    total += i
  }
  print(Str(total))
  var k = 0
  while true {
    k += 1
    if k > 4 { break }
  }
  print(Str(k))
  for i in 5..5 { print("never") }
  for i in 5..2 { print("never") }
  var count = 0
  for i in 0..3 {
    for j in 0..3 {
      if j > i { continue }
      count += 1
    }
  }
  print(Str(count))
}
//> 6765
//> negzeropos
//> 111
//> 25
//> 5
//> 6
