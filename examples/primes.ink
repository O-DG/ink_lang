// Sieve of Eratosthenes with timing. Uses two capabilities: io and time.
fn primes_below(n: Int) -> [Int] {
  let composite = [false; n]
  let out: [Int] = []
  for i in 2..n {
    if !composite[i] {
      push(out, i)
      var j = i * i
      while j < n {
        composite[j] = true
        j += i
      }
    }
  }
  return out
}

fn main() uses io, time {
  let t0 = clock_ns()
  let ps = primes_below(10000000)
  let ms = (clock_ns() - t0) / 1000000
  print(Str(len(ps)) + " primes below 10,000,000; largest: " + Str(ps[len(ps) - 1]))
  print("computed in " + Str(ms) + " ms")
}
