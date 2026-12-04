// run by tests/proc.sh: `try` in main ends the program with "error: ..." and status 1
fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd number " + Str(n)) }
  return ok(n / 2)
}

fn main() {
  print("before")
  let a = try half(5)
  print("not reached " + Str(a))
}
