// Result types (T!), `try` propagation and character literals.
struct Config { port: Int, name: Str }

fn parse_port(s: Str) -> Int! {
  match parse_int(s) {
    some(p) {
      if p < 1 || p > 65535 { return err("port out of range: " + s) }
      return ok(p)
    }
    none { return err("not a number: " + s) }
  }
}

fn make_config(port: Str, name: Str) -> Config! {
  let p = try parse_port(port)
  if len(name) == 0 { return err("empty name") }
  return ok(Config(port: p, name: name))
}

fn describe(r: Config!) -> Str {
  match r {
    ok(c) { return c.name + ":" + Str(c.port) }
    err(e) { return "error: " + e }
  }
}

fn half(x: Float) -> Float! {
  if x < 0.0 { return err("negative") }
  return ok(x / 2.0)
}

fn quarter(x: Float) -> Float! {
  return ok(try half(try half(x)))
}

fn count_digits(s: Str) -> Int {
  var n = 0
  for i in 0..len(s) {
    if s[i] >= '0' && s[i] <= '9' { n += 1 }
  }
  return n
}

fn all_ok(xs: [Str]) -> Bool! {
  for x in xs {
    let _ = try parse_port(x)
  }
  return ok(true)
}

fn main() uses io {
  print(describe(make_config("8080", "web")))
  print(describe(make_config("99999", "web")))
  print(describe(make_config("abc", "web")))
  print(describe(make_config("80", "")))
  print(Str(unwrap(quarter(10.0))))
  match quarter(-1.0) {
    ok(_) { print("unexpected") }
    err(e) { print(e) }
  }
  let r: Int! = err("stored")
  match r {
    err(e) { print(e) }
    _ { print("ok") }
  }
  let rs = [ok(1), err("second"), ok(3)]
  var good = 0
  for item in rs {
    match item {
      ok(v) { good += v }
      err(_) { good += 100 }
    }
  }
  print(Str(good))
  print(Str(count_digits("a1b22c333")) + " " + Str('A') + " " + Str('\n') + " " + Str('\''))
  print(Str(unwrap(all_ok(["1", "2"]))))
  print(Str(unwrap(parse_port("70000"))))
}
//> web:8080
//> error: port out of range: 99999
//> error: not a number: abc
//> error: empty name
//> 2.5
//> negative
//> stored
//> 104
//> 6 65 10 39
//> true
//trap: panic at line 77: port out of range: 70000
