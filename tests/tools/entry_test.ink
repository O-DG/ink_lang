// `ink test` on a file whose main and tests declare no effects (run by tests/proc.sh).
fn stamp() -> Bool uses time { return clock_ns() > 0 }

fn test_time() { assert(stamp(), "clock") }

fn test_print() {
  print("from a test")
  assert(len(args()) >= 0, "args")
}

fn main() {
  print("main is not run by ink test")
  let _ = stamp()
}
