// primes below 10,000,000, computed five times
fn main() uses io {
  let n = 10000000
  var count = 0
  for round in 0..5 {
    let composite = [false; n]
    count = 0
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
  }
  print(Str(count))
}
