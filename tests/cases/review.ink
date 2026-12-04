// Regression tests from the adversarial review (runtime behaviour).
import "lib/overflow.ink"

fn g() -> Int { return 42 }

fn opt_fn(f: (fn() -> Int)?) -> Int {
  match f {
    some(real) { return real() }
    none { return 0 }
  }
}

fn pick(flag: Bool) -> fn() -> (fn() -> Int) {
  return fn() -> (fn() -> Int) {
    if flag { return g }
    return fn() -> Int { return -1 }
  }
}

fn must(s: Str) -> Int { return parse_int(s) ?? panic("not a number: " + s) }

fn main() uses io {
  print(Str(find("abc", "b", 9223372036854775807)) + " " + Str(find("abc", "", 3)) + " " + Str(find("abc", "c", 2)) + " " + Str(find("", "a", 0)))
  let none_fn: (fn() -> Int)? = none
  print(Str(opt_fn(some(g))) + " " + Str(opt_fn(none_fn)))
  print(Str(pick(true)()()) + " " + Str(pick(false)()()))
  let fs: [(fn() -> Int)?] = [some(g), none]
  print(Str(opt_fn(fs[0]) + opt_fn(fs[1])))
  print(Str(must("12")))
  print(Str(bump(5)))
}
//> -1 3 2 -1
//> 42 0
//> 42 -1
//> 42
//> 12
//trap: integer overflow at lib/overflow.ink:5
