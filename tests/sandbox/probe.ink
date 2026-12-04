// Sandbox probe for tests/sandbox.sh:  probe read <path>  |  probe write <path> <text>
fn main() uses io, fs, env {
  let a = args()
  if len(a) >= 3 && a[1] == "read" {
    match read_file(a[2]) {
      ok(s) { print("read " + s) }
      err(e) { print("refused") }
    }
  } else if len(a) >= 4 && a[1] == "write" {
    match write_file(a[2], a[3]) {
      ok(_) { print("written") }
      err(e) { print("refused") }
    }
  } else {
    print("usage: probe read <path> | probe write <path> <text>")
  }
}
