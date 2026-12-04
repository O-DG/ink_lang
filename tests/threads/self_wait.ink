// A thread that would wait for itself panics (it would never end).
fn main() {
  let me: Chan<Thread> = chan_new()
  let t = thread_start(fn() {
    let self = unwrap(chan_recv(me))
    thread_wait(self)
  })
  chan_send(me, t)
  thread_wait(t)
  print("not reached")
}
