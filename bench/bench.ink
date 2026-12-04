// Ink benchmark suite. Each benchmark prints "name result milliseconds".
// The same workloads are implemented in bench/bench.js for comparison.

fn fib(n: Int) -> Int {
  if n < 2 { return n }
  return fib(n - 1) + fib(n - 2)
}

// Sieve of Eratosthenes: number of primes below n.
fn sieve(n: Int) -> Int {
  let composite = [false; n]
  var count = 0
  for i in 2..n {
    if !composite[i] {
      count += 1
      var j = i * i
      while j < n {
        composite[j] = true
        j += i
      }
    }
  }
  return count
}

// Longest Collatz chain start below limit.
fn collatz(limit: Int) -> Int {
  var best = 0
  var best_start = 0
  for start in 1..limit {
    var n = start
    var steps = 0
    while n != 1 {
      if n & 1 == 0 { n = n >> 1 } else { n = 3 * n + 1 }
      steps += 1
    }
    if steps > best {
      best = steps
      best_start = start
    }
  }
  return best_start
}

// Dense matrix multiplication (n x n), returns a checksum.
fn matmul(n: Int) -> Float {
  let a = [0.0; n * n]
  let b = [0.0; n * n]
  let c = [0.0; n * n]
  for i in 0..n {
    for j in 0..n {
      a[i * n + j] = Float(i + j) / Float(n)
      b[i * n + j] = Float(i - j) / Float(n)
    }
  }
  for i in 0..n {
    for k in 0..n {
      let aik = a[i * n + k]
      for j in 0..n {
        c[i * n + j] = c[i * n + j] + aik * b[k * n + j]
      }
    }
  }
  var sum = 0.0
  for i in 0..n * n { sum = sum + c[i] }
  return sum
}

struct Body { var x: Float, var y: Float, var z: Float, var vx: Float, var vy: Float, var vz: Float, mass: Float }

// N-body style particle simulation on heap-allocated structs.
fn nbody(steps: Int) -> Float {
  let bodies: [Body] = []
  for i in 0..8 {
    let f = Float(i)
    push(bodies, Body(x: f, y: f * 0.5, z: 0.0 - f, vx: 0.0, vy: 0.1 * f, vz: 0.0, mass: 1.0 + f))
  }
  let n = len(bodies)
  for step in 0..steps {
    for i in 0..n {
      let bi = bodies[i]
      for j in i + 1..n {
        let bj = bodies[j]
        let dx = bi.x - bj.x
        let dy = bi.y - bj.y
        let dz = bi.z - bj.z
        let d2 = dx * dx + dy * dy + dz * dz + 0.01
        let mag = 0.001 / (d2 * sqrt(d2))
        bi.vx = bi.vx - dx * bj.mass * mag
        bi.vy = bi.vy - dy * bj.mass * mag
        bi.vz = bi.vz - dz * bj.mass * mag
        bj.vx = bj.vx + dx * bi.mass * mag
        bj.vy = bj.vy + dy * bi.mass * mag
        bj.vz = bj.vz + dz * bi.mass * mag
      }
    }
    for b in bodies {
      b.x = b.x + 0.001 * b.vx
      b.y = b.y + 0.001 * b.vy
      b.z = b.z + 0.001 * b.vz
    }
  }
  var e = 0.0
  for b in bodies { e = e + 0.5 * b.mass * (b.vx * b.vx + b.vy * b.vy + b.vz * b.vz) }
  return e
}

enum Tree {
  Leaf
  Node(Tree, Tree)
}

fn build(depth: Int) -> Tree {
  if depth == 0 { return Tree.Leaf }
  return Tree.Node(build(depth - 1), build(depth - 1))
}

fn count(t: Tree) -> Int {
  match t {
    Tree.Leaf { return 1 }
    Tree.Node(l, r) { return count(l) + count(r) + 1 }
  }
}

// Allocation-heavy: build and walk binary trees.
fn trees(depth: Int, rounds: Int) -> Int {
  var total = 0
  for i in 0..rounds { total += count(build(depth)) }
  return total
}

// FNV-1a style hashing over a byte array with wrapping arithmetic.
fn hash(n: Int) -> Int {
  let data = [0; 4096]
  for i in 0..4096 { data[i] = (i * 31 + 7) & 255 }
  var h = 1469598103934665603
  for round in 0..n {
    for b in data {
      h = (h ^ b) *% 1099511628211
    }
  }
  return h & 0xffffffff
}

fn report(name: Str, result: Str, t0: Int) uses io, time {
  print(name + " " + result + " " + Str((clock_ns() - t0) / 1000000))
}

fn main() uses io, time {
  var t = clock_ns()
  let r1 = fib(35)
  report("fib(35)", Str(r1), t)
  t = clock_ns()
  let r2 = sieve(20000000)
  report("sieve(2e7)", Str(r2), t)
  t = clock_ns()
  let r3 = collatz(1000000)
  report("collatz(1e6)", Str(r3), t)
  t = clock_ns()
  let r4 = matmul(300)
  report("matmul(300)", Str(r4), t)
  t = clock_ns()
  let r5 = nbody(300000)
  report("nbody(3e5)", Str(r5), t)
  t = clock_ns()
  let r6 = trees(18, 20)
  report("trees(18x20)", Str(r6), t)
  t = clock_ns()
  let r7 = hash(5000)
  report("hash(5000x4k)", Str(r7), t)
}
