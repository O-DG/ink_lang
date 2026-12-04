// Regression tests from the review of the C back end: results must be the same
// on every back end.
enum Color { Red, Green }

fn scale(x: Float, y: Float, z: Float) -> Float { return x * y - z }

fn main() uses io {
  // a*b-c must not be fused into one operation
  let x = 0.1
  let y = 10.0
  print(Str(x * y - 1.0))
  let big = 1e308
  print(Str(big * 10.0 - big * 10.0))
  print(Str(scale(0.1, 10.0, 1.0)) + " " + Str(1.0 - x * y))
  var acc = 1.0
  acc -= x * y
  acc += 0.1 * 3.0 - 0.3
  print(Str(acc))
  // `none ?? x` with value types
  let a: Int = none ?? 5
  let b: Float = none ?? 2.5
  let c: Bool = none ?? true
  let d: Color = none ?? Color.Green
  let e: Str = none ?? "s"
  print(Str(a) + " " + Str(b) + " " + Str(c) + " " + Str(d == Color.Green) + " " + e)
  // line endings and special bytes pass through unchanged
  write("x\ny\nz\n")
  print(Str(len("a\x1ab")))
}
//> 0.0
//> nan
//> 0.0 0.0
//> 5.551115123125783e-17
//> 5 2.5 true true s
//> x
//> y
//> z
//> 3
