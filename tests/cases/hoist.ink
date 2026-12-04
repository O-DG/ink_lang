// Loop-invariant hoisting must not change where (or whether) a trap happens.
fn big() -> Int { return 4000000000 }

// Invariant overflowing product in a loop that never runs: no trap.
fn never_runs(n: Int) -> Int {
  var t = 0
  for i in 0..0 { t += n * n * n }
  var k = 0
  while k < 0 {
    t += n * n * n
    k += 1
  }
  return t
}

// Invariant overflow behind a condition that is never true: no trap.
fn guarded(n: Int) -> Int {
  var t = 0
  for i in 0..5 {
    if i > 10 { t += n * n * n }
    t += i
  }
  return t
}

// A variable changed by an inner loop is not invariant in the outer one.
fn inner_mutation() -> Int {
  var m = 1
  var t = 0
  for i in 0..3 {
    t += m * 10
    for j in 0..2 { m += 1 }
  }
  return t
}

// Nested loops: i * n is invariant for the inner loop only.
fn nested(n: Int) -> Int {
  var t = 0
  for i in 0..n {
    for j in 0..n { t += i * n + j }
  }
  return t
}

fn main() uses io {
  let n = big()
  print(Str(never_runs(n)))
  print(Str(guarded(n)))
  print(Str(inner_mutation()))
  print(Str(nested(4)))
  // Side effects before the overflowing evaluation must still happen.
  for i in 0..3 {
    print("iteration " + Str(i))
    if i == 1 { print(Str(n * n * n)) }
  }
}
//> 0
//> 10
//> 90
//> 120
//> iteration 0
//> iteration 1
//trap: integer overflow at line 55
