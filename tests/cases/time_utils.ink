// format_utc (pure) and the shape of the clocks; sleep_ms waits at least as long as asked.
fn main() uses io, time {
  print(format_utc(0))
  print(format_utc(1796184392456))
  print(format_utc(951782400000) + " " + format_utc(951868799999))
  print(format_utc(-1) + " " + format_utc(-86400000 * 366))
  print(format_utc(253402300799999))
  let a = clock_ns()
  sleep_ms(30)
  let b = clock_ns()
  sleep_ms(0)
  sleep_ms(-5)
  print(Str(b - a >= 30000000) + " " + Str(b - a < 5000000000))
  let now = unix_ms()
  print(Str(now > 1700000000000) + " " + Str(len(format_utc(now))))
}
//> 1970-01-01T00:00:00.000Z
//> 2026-12-02T04:06:32.456Z
//> 2000-02-29T00:00:00.000Z 2000-02-29T23:59:59.999Z
//> 1969-12-31T23:59:59.999Z 1968-12-31T00:00:00.000Z
//> 9999-12-31T23:59:59.999Z
//> true true
//> true 24
