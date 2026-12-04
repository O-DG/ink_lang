// Cases from the fifth adversarial round that must work.
struct Tuple2 { x: Int, y: Int }

fn all_leave(n: Int) -> Int {
  let x = match n {
    0 { return 1 }
    _ { return 2 }
  }
}

fn after(k: Int) -> Int {
  let y = k + 1
  return y
}

fn main() {
  // a lambda parameter in an arm does not count as the variable being defined
  let n = 1
  let x = match n {
    1 {
      let f = fn(a: Int, b: Int, c: Int) -> Int { return a + b + c }
      f(1, 2, 3)
    }
    _ { 0 }
  }
  print(Str(x) + " " + Str(all_leave(0)) + " " + Str(after(3)))
  // the program's own Tuple2 next to tuple syntax
  let p = Tuple2(x: 1, y: 2)
  let t = (3, 4)
  // a function stored in a tuple
  let ft = (fn(k: Int) -> Int { return k * 5 }, 1)
  print(Str(p.x) + Str(t.0) + " " + Str(ft.0(2)) + " " + Str((ft.0)(3)))
  // a text line may begin with """word
  let a = """
    say:
    """quoted"""
    """
  print(a)
}
//> 6 1 4
//> 13 10 15
//> say:
//> """quoted"""
