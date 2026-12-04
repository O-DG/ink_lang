// Regression tests for the security review of `net`, driven by tests/net.sh:
//   review8 <echo-port> <drip-port>
// The echo server echoes everything; the drip server accepts data very slowly.

fn main() uses io, net, env {
  let a = args()
  let echo = parse_int(a[1]) ?? 0
  let drip = parse_int(a[2]) ?? 0

  // a closed handle must not act on a later connection that reuses its slot
  match net_connect("127.0.0.1", echo, 3000) {
    err(e) { print("error: " + e) }
    ok(c) {
      net_close(c)
      match net_connect("127.0.0.1", echo, 3000) {
        err(e) { print("error: " + e) }
        ok(d) {
          match net_send(c, "through the old handle", 1000) {
            ok(_) { print("FAIL: the closed handle sent data") }
            err(e) { print(e) }
          }
          net_close(c) // must not close d
          match net_send(d, "ping", 2000) {
            ok(n) { print("new connection still works: " + Str(n)) }
            err(e) { print("FAIL: " + e) }
          }
          match net_recv(d, 100, 2000) {
            ok(s) { print("echo: " + s) }
            err(e) { print("FAIL: " + e) }
          }
          net_close(d)
        }
      }
    }
  }

  // a peer that reads a little now and then cannot hold net_send beyond its time limit
  match net_connect("127.0.0.1", drip, 3000) {
    err(e) { print("error: " + e) }
    ok(s) {
      let big = [65; 4000000]
      match net_send(s, from_bytes(big), 1500) {
        ok(n) { print("FAIL: sent " + Str(n) + " bytes to a slow reader") }
        err(e) { print(Str(starts_with(e, "net_send: timed out"))) }
      }
      net_close(s)
    }
  }
}
