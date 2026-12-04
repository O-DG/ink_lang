// Server test, driven by tests/net/server_client.py: listens on a port chosen
// by the system, prints it, serves one client (echo in upper case), and checks
// the error cases.

fn upper(s: Str) -> Str {
  let b = bytes(s)
  for i in 0..len(b) {
    if b[i] >= 'a' && b[i] <= 'z' { b[i] = b[i] - 32 }
  }
  return from_bytes(b)
}

fn serve(l: NetListener) -> Str! uses io, net {
  let c = try net_accept(l, 10000)
  let line = try net_recv(c, 1000, 5000)
  let _ = try net_send(c, upper(line), 5000)
  net_close(c)
  return ok("served " + trim(line))
}

fn main() uses io, net {
  match net_listen("127.0.0.1", 0) {
    err(e) { print("error: " + e) }
    ok(l) {
      var port = -1
      match net_listener_port(l) {
        ok(p) { port = p }
        err(e) { print(e) }
      }
      print("port " + Str(port))
      match serve(l) {
        ok(s) { print(s) }
        err(e) { print("error: " + e) }
      }
      // nobody else connects: accept must time out
      match net_accept(l, 300) {
        ok(_) { print("unexpected connection") }
        err(e) { print(e) }
      }
      // the port is taken by this listener
      match net_listen("127.0.0.1", port) {
        ok(_) { print("unexpected: listened twice on one port") }
        err(e) { print(Str(starts_with(e, "net_listen: not allowed") || starts_with(e, "net_listen: cannot listen"))) }
      }
      net_close_listener(l)
      net_close_listener(l)
      match net_accept(l, 100) {
        ok(_) { print("unexpected: accepted after close") }
        err(e) { print(e) }
      }
    }
  }
  // not listed in INK_ALLOW_LISTEN
  match net_listen("0.0.0.0", 8080) {
    ok(_) { print("unexpected: listened without permission") }
    err(e) { print(e) }
  }
  // allowed, but not an address of this machine
  match net_listen("192.0.2.1", 0) {
    ok(_) { print("unexpected: listened on a foreign address") }
    err(e) { print(e) }
  }
  // names are not resolved
  match net_listen("localhost", 0) {
    ok(_) { print("unexpected: listened on a name") }
    err(e) { print(e) }
  }
}
