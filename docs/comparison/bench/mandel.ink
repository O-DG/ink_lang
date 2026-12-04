// Mandelbrot set, 1200 x 1200, up to 200 iterations: floating point
fn main() uses io {
  let size = 1200
  var total = 0
  for py in 0..size {
    let ci = Float(py) / Float(size) * 3.0 - 1.5
    for px in 0..size {
      let cr = Float(px) / Float(size) * 3.0 - 2.0
      var zr = 0.0
      var zi = 0.0
      var n = 0
      while n < 200 && zr * zr + zi * zi <= 4.0 {
        let t = zr * zr - zi * zi + cr
        zi = 2.0 * zr * zi + ci
        zr = t
        n += 1
      }
      total += n
    }
  }
  print(Str(total))
}
