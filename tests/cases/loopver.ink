// Loops that the native back end emits in two versions (checked / pre-checked).
fn saxpy(a: Float, x: [Float], y: [Float], n: Int) {
  for j in 0..n { y[j] = y[j] + a * x[j] }
}

fn row_sum(m: [Int], width: Int, row: Int) -> Int {
  var s = 0
  for j in 0..width { s += m[row * width + j] }
  return s
}

fn shift_left(xs: [Int], by: Int) {
  for j in 0..len(xs) - by { xs[j] = xs[j + by] }
}

fn main() uses io {
  let x = [1.0, 2.0, 3.0, 4.0]
  let y = [0.5; 4]
  saxpy(2.0, x, y, 4)
  print(Str(y[0]) + " " + Str(y[3]))
  saxpy(1.0, y, y, 4)          // the same array on both sides
  print(Str(y[0]) + " " + Str(y[3]))
  saxpy(1.0, x, y, 0)          // no iterations
  let m = [1, 2, 3, 4, 5, 6]
  print(Str(row_sum(m, 3, 0)) + " " + Str(row_sum(m, 3, 1)))
  shift_left(m, 2)
  print(Str(m[0]) + Str(m[1]) + Str(m[2]) + Str(m[3]) + Str(m[4]) + Str(m[5]))
  // the checked version must run, do the first iterations, then trap
  let small = [0; 3]
  for j in 0..5 {
    small[j] = j + 1
    print(Str(small[j]))
  }
}
//> 2.5 8.5
//> 5.0 17.0
//> 6 15
//> 345656
//> 1
//> 2
//> 3
//trap: index out of bounds at line 31
