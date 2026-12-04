// Cases from an adversarial test of the 0.5 features.
const LIMIT: Int = 3
const NAME: Str = "admin"

fn kind(n: Int) -> Str {
  match n {
    LIMIT { return "limit" }
    0 | 1 { return "small" }
    _ { return "other" }
  }
}

fn role(s: Str) -> Int {
  match s {
    NAME | "root" { return 2 }
    _ { return 0 }
  }
}

fn count(m: IntMap<Str>) -> Int { return imap_len(m) }

fn main() {
  print(kind(3) + " " + kind(1) + " " + kind(9) + " " + Str(role("admin")) + Str(role("root")) + Str(role("x")))
  let m: IntMap<Str> = {}
  m[1] = "one"
  let e: Map<Int> = {}
  print((m[1] ?? "none") + " " + Str(count({})) + " " + Str(map_len(e)))
  print(format_date(date_from_days(-719529)) + " " + format_date(Date(year: -44, month: 3, day: 15)) + " " + format_date(Date(year: 7, month: 1, day: 2)))
}
//> limit small other 220
//> one 0 0
//> -0001-12-31 -0044-03-15 0007-01-02
