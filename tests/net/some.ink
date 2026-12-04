// net_send_some never waits, net_wait with nothing to watch is a plain wait,
// and more connections than the old backlog of 16 can wait (25 here) to be accepted.
fn main() uses io, net, time {
  let l = unwrap(net_listen("127.0.0.1", 0))
  let port = unwrap(net_listener_port(l))
  let conns: [NetConn] = []
  for i in 0..25 { push(conns, unwrap(net_connect("127.0.0.1", port, 5000))) }
  let served: [NetConn] = []
  for i in 0..25 { push(served, unwrap(net_accept(l, 5000))) }
  print("connected " + Str(len(conns)) + ", accepted " + Str(len(served)))
  // more than the earlier limit of 64 connections in one process
  let extra: [NetConn] = []
  for i in 0..60 {
    push(extra, unwrap(net_connect("127.0.0.1", port, 5000)))
    push(extra, unwrap(net_accept(l, 5000)))
  }
  let watched = unwrap(net_wait(extra, [l], 20))
  print("open " + Str(len(conns) + len(served) + len(extra)) + ", ready " + Str(len(watched)))
  for c in extra { net_close(c) }
  let peer = unwrap(net_peer(served[0]))
  print("peer " + Str(starts_with(peer, "127.0.0.1:")) + " " + Str(unwrap(parse_int(substr(peer, 10, len(peer)))) > 0))
  let none_c: [NetConn] = []
  let none_l: [NetListener] = []
  let t0 = clock_ns()
  match net_wait(none_c, none_l, 50) {
    ok(r) { print("empty wait: " + Str(len(r)) + " ready, waited " + Str((clock_ns() - t0) / 1000000 >= 45)) }
    err(e) { print("empty wait: " + e) }
  }
  // the other side (served[0]) never reads: sending must stop taking bytes, not wait
  let chunk = repeat_str("x", 32768)
  var sent = 0
  var rounds = 0
  var blocked = false
  let t1 = clock_ns()
  while !blocked && rounds < 20000 {
    match net_send_some(conns[0], chunk) {
      ok(n) {
        sent += n
        if n == 0 { blocked = true }
      }
      err(e) {
        print("send_some: " + e)
        blocked = true
      }
    }
    rounds += 1
  }
  print("send_some: blocked " + Str(blocked) + ", took some " + Str(sent > 32768) + ", quick " + Str((clock_ns() - t1) / 1000000 < 3000))
  // after the reader takes data, sending works again
  let got = unwrap(net_recv(served[0], 32768, 2000))
  var again = 0
  var tries = 0
  while again == 0 && tries < 200 {
    let more = unwrap(net_recv(served[0], 32768, 100))
    again = unwrap(net_send_some(conns[0], "tail"))
    tries += 1
  }
  print("after reading: " + Str(len(got) > 0) + " " + Str(again))
  print("empty data: " + Str(unwrap(net_send_some(conns[1], ""))))
  net_close(conns[2])
  match net_send_some(conns[2], "x") {
    ok(n) { print("closed: sent") }
    err(e) { print("closed: " + e) }
  }
  for c in conns { net_close(c) }
  for c in served { net_close(c) }
  net_close_listener(l)
}
