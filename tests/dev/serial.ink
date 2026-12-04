// Talks to a serial device. Usage: serial <device> [<device that must be refused>]
fn main() uses io, env, dev {
  let a = args()
  if len(a) < 2 {
    eprint("usage: serial <device>")
    exit(2)
  }
  if len(a) > 2 {
    match dev_open(a[2]) {
      ok(_) { print("refused: no") }
      err(e) { print("refused: " + e) }
    }
  }
  match dev_open(a[1]) {
    err(e) { print("open: " + e) }
    ok(d) {
      match dev_serial(d, 115200) {
        ok(_) { print("serial: ok") }
        err(e) { print("serial: " + e) }
      }
      match dev_serial(d, 12345) {
        ok(_) { print("odd speed: ok") }
        err(e) { print("odd speed: " + e) }
      }
      match dev_write(d, "hello device\n", 2000) {
        ok(n) { print("wrote " + Str(n)) }
        err(e) { print("write: " + e) }
      }
      // the other end answers in upper case
      var answer = ""
      var tries = 0
      while find(answer, "\n", 0) < 0 && tries < 50 {
        match dev_read(d, 100, 100) {
          ok(s) { answer = answer + s }
          err(e) {
            print("read: " + e)
            tries = 50
          }
        }
        tries += 1
      }
      print("answer: " + trim(answer))
      match dev_read(d, 100, 50) {
        ok(s) { print("quiet: " + Str(len(s)) + " bytes") }
        err(e) { print("quiet: " + e) }
      }
      dev_close(d)
      dev_close(d)
      match dev_read(d, 1, 10) {
        ok(_) { print("after close: read") }
        err(e) { print("after close: " + e) }
      }
    }
  }
}
