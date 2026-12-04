// A panic in a thread stops the whole program with status 3.
fn main() uses time {
  let t = thread_start(fn() { panic("stopped in a thread") })
  thread_wait(t)
  sleep_ms(2000)
  print("not reached")
}
