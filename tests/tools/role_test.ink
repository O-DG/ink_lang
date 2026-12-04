// Under `ink test`, a test can start its own executable again in another role:
// started with anything but the name of a test, the test program runs the file's main.
// Also net_lines / net_read_line and proc_wait_any. Run by tests/proc.sh with `ink test`.
fn client(port: Int) -> Bool! uses net {
  let c = try net_connect("127.0.0.1", port, 3000)
  try net_send(c, "alpha\nbe", 3000)
  try net_send(c, "ta\r\ngamma", 3000)
  net_close(c)
  return ok(true)
}

fn main() {
  let a = args()
  if len(a) >= 3 && a[1] == "client" {
    try client(parse_int(a[2]) ?? 0)
    print("client done")
  } else if len(a) >= 3 && a[1] == "drip" {
    // one byte every 100 ms, never a line end
    let c = try net_connect("127.0.0.1", parse_int(a[2]) ?? 0, 3000)
    for i in 0..20 {
      let _ = net_send(c, "x", 1000)
      sleep_ms(100)
    }
    net_close(c)
  } else if len(a) >= 2 && a[1] == "quick" {
    print("quick done")
  } else if len(a) >= 2 && a[1] == "slow" {
    sleep_ms(30000)
  } else {
    print("no role")
  }
}

fn test_role_and_lines() -> Bool! {
  let l = try net_listen("127.0.0.1", 0)
  let child = try proc_start(args()[0], ["client", Str(try net_listener_port(l))], "")
  let conn = try net_accept(l, 5000)
  let r = net_lines(conn)
  let got: [Str] = []
  while true {
    match try net_read_line(r, 5000) {
      some(line) { push(got, line) }
      none { break }
    }
  }
  net_close(conn)
  net_close_listener(l)
  let res = try proc_wait(child, 5000)
  expect_str(join(got, "|"), "alpha|beta|gamma", "lines")
  expect_str(trim(res.out), "client done", "the role ran the file's main")
  expect_int(res.status, 0, "status")
  return ok(true)
}

fn test_wait_any() -> Bool! {
  let slow = try proc_start(args()[0], ["slow"], "")
  let quick = try proc_start(args()[0], ["quick"], "")
  let ps = [slow, quick]
  expect_int(proc_wait_any(ps, 10000), 1, "the quick one ends first")
  expect_str(trim((try proc_wait(quick, 1000)).out), "quick done", "its output")
  expect_int(proc_wait_any(ps, 150), -1, "the slow one is still running")
  proc_stop(slow)
  expect_int(proc_wait_any(ps, 150), -1, "nothing left")
  return ok(true)
}

// The time limit of net_read_line is for the whole line: bytes that keep coming do not extend it.
fn test_line_time_limit() -> Bool! {
  let l = try net_listen("127.0.0.1", 0)
  let peer = try proc_start(args()[0], ["drip", Str(try net_listener_port(l))], "")
  let r = net_lines(try net_accept(l, 5000))
  let start = clock_ns()
  let got = net_read_line(r, 400)
  let took = (clock_ns() - start) / 1000000
  proc_stop(peer)
  net_close_listener(l)
  expect_bool(is_err(got), true, "no line within the limit")
  expect_bool(took < 1500, true, "gave up after " + Str(took) + " ms")
  return ok(true)
}

// A started program does not hold this program's sockets: closing one reaches the other side.
fn test_close_reaches_peer_while_a_program_runs() -> Bool! {
  let l = try net_listen("127.0.0.1", 0)
  let client = try net_connect("127.0.0.1", try net_listener_port(l), 2000)
  let server = try net_accept(l, 2000)
  let worker = try proc_start(args()[0], ["slow"], "")
  net_close(server)
  let seen = net_recv(client, 100, 2000)
  proc_stop(worker)
  net_close(client)
  net_close_listener(l)
  expect_bool(is_ok(seen), true, "the end of the connection arrives")
  expect_int(len(seen ?? "x"), 0, "nothing more to read")
  return ok(true)
}
