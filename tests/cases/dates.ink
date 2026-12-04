// Calendar dates and sorted copies.
fn main() {
  let d = unwrap(parse_date("2026-12-03"))
  print(Str(date_days(d)) + " " + Str(date_weekday(d)) + " " + format_date(date_add_days(d, 30)) + " " + format_date(date_add_days(d, -400)))
  print(Str(is_none(parse_date("2026-02-30"))) + Str(is_none(parse_date("2026-13-01"))) + Str(is_none(parse_date("2026-1-01"))) + Str(is_some(parse_date("2024-02-29"))) + Str(is_none(parse_date("2100-02-29"))) + Str(is_some(parse_date("2000-02-29"))))
  print(Str(date_days(Date(year: 1970, month: 1, day: 1))) + " " + Str(date_days(Date(year: 1969, month: 12, day: 31))) + " " + format_date(date_from_days(-1)) + " " + format_date(date_from_days(0)) + " " + Str(date_weekday(Date(year: 1970, month: 1, day: 1))))
  let a = unwrap(parse_date("2024-02-28"))
  let b = unwrap(parse_date("2024-03-01"))
  print(Str(date_days(b) - date_days(a)) + " " + format_date(Date(year: 7, month: 3, day: 9)) + " " + Str(date_weekday(Date(year: 2000, month: 1, day: 1))) + " " + Str(date_weekday(Date(year: 1900, month: 1, day: 1))))
  var ok = true
  for n in -800000..800000 {
    if n % 997 == 0 && date_days(date_from_days(n)) != n { ok = false }
  }
  print(Str(ok))
  let xs = [3, 1, 2]
  let ys = sorted_by(xs, fn(p: Int, q: Int) -> Bool { return p < q })
  print(Str(xs[0]) + Str(xs[1]) + Str(xs[2]) + " " + Str(ys[0]) + Str(ys[1]) + Str(ys[2]))
}
//> 20790 3 2027-01-02 2025-10-29
//> truetruetruetruetruetrue
//> 0 -1 1969-12-31 1970-01-01 3
//> 2 0007-03-09 5 0
//> true
//> 312 123
