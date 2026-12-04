// match on values: strings, integers, several values per arm, a final `_` arm.
const TOP: Int = 100

fn level(name: Str) -> Int {
  match name {
    "debug" { return 0 }
    "info" { return 1 }
    "warn" | "warning" { return 2 }
    "error" { return 3 }
    _ { return -1 }
  }
}

fn kind(n: Int) -> Str {
  match n {
    0 { return "zero" }
    1 | 2 | 3 { return "small" }
    -1 { return "minus one" }
    TOP { return "top" }
    _ { }
  }
  return "other"
}

fn count_calls(c: [Int]) -> Str {
  push(c, 1)
  return "b"
}

fn main() uses io {
  print(Str(level("debug")) + Str(level("warn")) + Str(level("warning")) + Str(level("error")) + " " + Str(level("x")))
  print(kind(0) + " " + kind(2) + " " + kind(-1) + " " + kind(100) + " " + kind(7))
  let calls: [Int] = []
  var hit = ""
  match count_calls(calls) {
    "a" { hit = "A" }
    "b" { hit = "B" }
    _ { hit = "?" }
  }
  print(hit + " " + Str(len(calls)))
  for w in ["on", "off", "maybe"] {
    match w {
      "on" { print("1") }
      "off" {
        match len(w) {
          3 { print("0") }
          _ { print("?") }
        }
      }
      _ { continue }
    }
  }
  let m: Map<Str> = map_new()
  map_set(m, "mode", "fast")
  match map_get(m, "mode") {
    "fast" { print("fast mode") }
    _ { print("default mode") }
  }
  match 'x' {
    'x' | 'y' { print("letter") }
    _ { }
  }
  match 1.5 {
    1.5 { print("float") }
    _ { }
  }
  match len(calls) == 1 {
    true { print("yes") }
    _ { print("no") }
  }
}
//> 0223 -1
//> zero small minus one top other
//> B 1
//> 1
//> 0
//> fast mode
//> letter
//> float
//> yes
