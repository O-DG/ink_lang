// `==` and `!=` on optionals of Int, Float, Bool, Str and payload-free enums:
// against another optional, a plain value, or none.
enum Color { Red, Green, Blue }

struct Opts { sort: Color?, name: Str? }

fn pick(n: Int) -> Int? { return n > 0 ? some(n) : none }

fn word(n: Int) -> Str? { return n > 0 ? some("w" + Str(n)) : none }

fn frac(n: Int) -> Float? { return n > 0 ? some(Float(n) / 2.0) : none }

fn flag(n: Int) -> Bool? { return n > 0 ? some(n % 2 == 0) : none }

fn b(x: Bool) -> Str { return x ? "T" : "F" }

fn main() uses io {
  print(b(pick(3) == 3) + b(pick(3) == 4) + b(pick(0) == 3) + b(pick(3) != 3) + b(pick(0) != 3))
  print(b(pick(0) == none) + b(pick(3) == none) + b(pick(3) != none) + b(pick(0) != none))
  print(b(pick(3) == pick(3)) + b(pick(3) == pick(4)) + b(pick(0) == pick(0)) + b(pick(0) == pick(1)) + b(pick(1) != pick(0)))
  print(b(word(2) == "w2") + b(word(2) == "w3") + b(word(0) == "w2") + b(word(2) == word(2)) + b(word(0) == word(0)) + b(word(0) != none))
  print(b(frac(3) == 1.5) + b(frac(3) == frac(4)) + b(frac(0) == none) + b(flag(2) == true) + b(flag(3) == true) + b(flag(0) == false) + b(flag(0) == flag(0)))
  let o = Opts(sort: some(Color.Green), name: none)
  print(b(o.sort == Color.Green) + b(o.sort == Color.Red) + b(o.sort != none) + b(o.name == none) + b(o.name == "x"))
  let m: Map<Int> = map_new()
  map_set(m, "a", 1)
  print(b(map_get(m, "a") == 1) + b(map_get(m, "b") == 1) + b(map_get(m, "b") == none) + b(parse_int("12") == 12))
  let big = pick(9007199254740993)
  print(b(big == 9007199254740993) + b(big == 9007199254740992))
  if pick(2) == 2 && word(1) != none { print("ok") }
}
//> TFFFT
//> TFTF
//> TFTFT
//> TFFTTF
//> TFTTFFT
//> TFTTF
//> TFTT
//> TF
//> ok
