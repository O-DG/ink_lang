// A library for tests/wasm_host/run.mjs: `pub` functions that exchange strings and arrays with the host.
pub fn shout(s: Str) -> Str { return to_upper(s) + "!" }

pub fn evens(n: Int) -> [Int] {
  let out: [Int] = []
  for i in 0..n {
    if i % 2 == 0 { push(out, i) }
  }
  return out
}

pub fn total(xs: [Int]) -> Int { return fold(xs, 0, fn(a: Int, x: Int) -> Int { return a + x }) }

pub fn mean(xs: [Float]) -> Float {
  if len(xs) == 0 { return 0.0 }
  return fold(xs, 0.0, fn(a: Float, x: Float) -> Float { return a + x }) / Float(len(xs))
}

pub fn longest(words: [Str]) -> Str {
  var best = ""
  for w in words {
    if len(w) > len(best) { best = w }
  }
  return best
}

pub fn words(s: Str) -> [Str] { return split(s, " ") }
