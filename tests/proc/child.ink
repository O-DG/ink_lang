// Helper for the proc tests: does what its first argument says.
fn upper(s: Str) -> Str {
  let b = bytes(s)
  for i in 0..len(b) {
    if b[i] >= 'a' && b[i] <= 'z' { b[i] = b[i] - 32 }
  }
  return from_bytes(b)
}

fn main() uses io, env {
  let a = args()
  if len(a) < 2 { exit(0) }
  let cmd = a[1]
  if cmd == "echo" {
    for i in 2..len(a) { print("<" + a[i] + ">") }
  } else if cmd == "upper" {
    while true {
      match read_line() {
        some(line) { print(upper(line)) }
        none { break }
      }
    }
  } else if cmd == "cat" {
    while true {
      let chunk = read_bytes(4096)
      if len(chunk) == 0 { break }
      write(chunk)
    }
  } else if cmd == "exit" {
    exit(unwrap(parse_int(a[2])))
  } else if cmd == "err" {
    print("to out")
    eprint("to err")
    exit(1)
  } else if cmd == "big" {
    let n = unwrap(parse_int(a[2]))
    let line = "0123456789012345678901234567890123456789012345678\n"
    for i in 0..n / 50 { write(line) }
  } else if cmd == "sleep" {
    sleep_ms(30000)
  } else if cmd == "spin" {
    var x = 0
    while true { x = (x + 1) % 1000 }
  }
}
