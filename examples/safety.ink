// What Ink does instead of undefined behaviour.
// Every line marked TRAP stops the program with a precise message instead of
// silently corrupting memory or wrapping around.
//
//   ink run examples/safety.ink

fn average(xs: [Int]) -> Int! {
  if len(xs) == 0 { return err("average of an empty list") }
  var sum = 0
  for x in xs { sum += x }        // TRAP "integer overflow" if the sum exceeds 64 bits
  return ok(sum / len(xs))
}

fn checksum(data: [Int]) -> Int {
  var h = 17
  for b in data { h = (h *% 31) +% b }   // wrapping is explicit: +% -% *%
  return h
}

// This function is pure: it has no `uses` clause, so it cannot print, read,
// or look at the clock — and neither can anything it calls.
fn clamp(x: Int, lo: Int, hi: Int) -> Int {
  return max(lo, min(x, hi))
}

fn main() uses io {
  let xs = [3, 5, 8]
  print("average: " + Str(unwrap(average(xs))))
  print("checksum: " + Str(checksum(xs)))
  print("clamp: " + Str(clamp(120, 0, 100)))

  let empty: [Int] = []
  match average(empty) {
    ok(v) { print("average: " + Str(v)) }
    err(e) { print("handled error: " + e) }
  }

  let i = len(xs) + 2
  print("about to read xs[" + Str(i) + "] ...")
  print(Str(xs[i]))                // TRAP "index out of bounds at line 40"
}
