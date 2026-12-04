// Regression tests for the review of named modules.
import "lib/rev7.ink" as Shape

// the importing program may use the same names
enum Level { Low, High(Int) }
fn area(n: Int) -> Int { return n * 1000 }
fn size(n: Int) -> Int { return n * 100 }

fn main() uses io {
  print(Str(Shape.locals()))                  // 6 + 5 + 8, never the functions above
  print(Str(Shape.shape_area(Shape.unit())))  // the module is named like its own enum
  let b: Shape.Box<Int> = Shape.Box(v: 4)     // T is the type parameter, not Shape.T
  let c: Shape.Box<Str> = Shape.Box(v: "s")
  print(Str(b.v) + c.v + Str(Shape.id(5)) + Shape.id("x") + Str(Shape.T(x: 9).x))
  let lv = Level.High(3)                      // an enum of the program, not a module
  match lv {
    Level.High(n) { print("high" + Str(n)) }
    Level.Low { print("low") }
  }
  print(Str(area(1) + size(1) + Shape.LIMIT))
}
//> 19
//> 3
//> 4s5x9
//> high3
//> 1110
