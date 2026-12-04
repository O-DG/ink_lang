// Network test program, driven by tests/net.sh:  client <port>
// (an echo server listens on 127.0.0.1:<port>; the message "quiet" gets no answer)

fn recv_all(c: NetConn, want: Int) -> Str! uses net {
  let parts: [Str] = []
  var got = 0
  while got < want {
    let part = try net_recv(c, want - got, 5000)
    if len(part) == 0 { return err("closed after " + Str(got) + " bytes") }
    push(parts, part)
    got += len(part)
  }
  return ok(join(parts, ""))
}

fn session(port: Int) -> Str! uses io, net {
  let c = try net_connect("127.0.0.1", port, 3000)
  let sent = try net_send(c, "hello ink\n", 5000)
  print("sent " + Str(sent))
  print("echo: " + trim(try recv_all(c, sent)))

  // a message larger than the transfer buffer, with every byte value
  let big: [Int] = []
  for i in 0..100000 { push(big, (i * 7 + i / 256) % 256) }
  let data = from_bytes(big)
  let n = try net_send(c, data, 10000)
  let back = try recv_all(c, n)
  print("big: " + Str(n) + " " + Str(back == data))

  // no answer: the receive must time out, not hang
  let _ = try net_send(c, "quiet", 5000)
  match net_recv(c, 100, 300) {
    ok(s) { print("unexpected data: " + s) }
    err(e) { print(e) }
  }
  net_close(c)
  net_close(c)
  match net_send(c, "after close", 1000) {
    ok(_) { print("unexpected: sent after close") }
    err(e) { print(e) }
  }
  return ok("done")
}

fn main() uses io, net, env {
  let a = args()
  let port = parse_int(a[1]) ?? 0
  match session(port) {
    ok(s) { print(s) }
    err(e) { print("error: " + e) }
  }
  // not listed in INK_ALLOW_NET
  match net_connect("example.com", 80, 1000) {
    ok(_) { print("unexpected: connected to a host that is not allowed") }
    err(e) { print(e) }
  }
  // allowed, but nothing listens there
  match net_connect("127.0.0.1", 1, 8000) {
    ok(_) { print("unexpected: connected to port 1") }
    err(e) { print(e) }
  }
  match net_connect("", 80, 1000) {
    ok(_) { print("unexpected") }
    err(e) { print(e) }
  }
}
