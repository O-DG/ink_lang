// `main` (and `test_...` functions) need not declare effects; other functions do.
fn stamp() -> Bool uses time { return clock_ns() > 0 }

fn shout(s: Str) uses io { print(to_upper(s)) }

fn test_never_run_here() -> Bool! {
  print("in a test")
  let _ = try write_file("x.txt", "x")
  return ok(stamp())
}

fn main() {
  print("plain")
  shout("loud")
  print(Str(stamp()) + " " + Str(len(args()) >= 0) + " " + Str(env_get("INK_NO_SUCH_VARIABLE") == none))
}
//> plain
//> LOUD
//> true true true
