// Serves several clients at once with net_wait; driven by tests/net/multi_client.py.
// Each message is answered in upper case; the server stops after 3 messages and 1 close.

fn upper(s: Str) -> Str {
  let b = bytes(s)
  for i in 0..len(b) {
    if b[i] >= 'a' && b[i] <= 'z' { b[i] = b[i] - 32 }
  }
  return from_bytes(b)
}

fn serve(l: NetListener) -> Str! uses io, net {
  var conns: [NetConn] = []
  var accepted = 0
  var messages = 0
  var closed = 0
  var rounds = 0
  while (messages < 3 || closed < 1) && rounds < 100 {
    rounds += 1
    let ready = try net_wait(conns, [l], 5000)
    if len(ready) == 0 { return err("no activity") }
    let keep: [NetConn] = []
    var drop = -1
    for i in ready {
      if i == len(conns) {
        match net_accept(l, 1000) {
          ok(c) {
            push(keep, c)
            accepted += 1
          }
          err(_) { } // the client gave up before it was accepted
        }
      } else {
        // an error on one client (for example a reset) closes that client, not the server
        match net_recv(conns[i], 1000, 1000) {
          err(_) {
            closed += 1
            drop = i
            net_close(conns[i])
          }
          ok(text) {
            if len(text) == 0 {
              closed += 1
              drop = i
              net_close(conns[i])
            } else {
              messages += 1
              print("got " + text)
              match net_send(conns[i], upper(text), 1000) {
                ok(_) { }
                err(_) {
                  drop = i
                  net_close(conns[i])
                }
              }
            }
          }
        }
      }
    }
    // the next round waits on the open connections, old and new
    let next: [NetConn] = []
    for i in 0..len(conns) {
      if i != drop { push(next, conns[i]) }
    }
    for c in keep { push(next, c) }
    conns = next
  }
  print("clients " + Str(accepted) + ", messages " + Str(messages) + ", closed " + Str(closed))
  // the remaining client is quiet: waiting must time out with nothing ready
  let quiet = try net_wait(conns, [l], 200)
  print("ready after quiet wait: " + Str(len(quiet)))
  // a closed connection in the list is an error
  net_close(conns[0])
  match net_wait(conns, [l], 100) {
    ok(_) { print("unexpected: waited on a closed connection") }
    err(e) { print(e) }
  }
  let no_conns: [NetConn] = []
  let no_listeners: [NetListener] = []
  match net_wait(no_conns, no_listeners, 100) {
    ok(ready) { print("waited on nothing: " + Str(len(ready)) + " ready") }
    err(e) { print(e) }
  }
  return ok("done")
}

fn main() uses io, net {
  match net_listen("127.0.0.1", 0) {
    err(e) { print("error: " + e) }
    ok(l) {
      match net_listener_port(l) {
        ok(p) { print("port " + Str(p)) }
        err(e) { print(e) }
      }
      match serve(l) {
        ok(s) { print(s) }
        err(e) { print("error: " + e) }
      }
    }
  }
}
