// Starting a thread needs the effects of the function it runs; a channel needs its type.
fn quiet() {
  let t = thread_start(fn() uses io { print("x") })
  thread_wait(t)
}

fn untyped() {
  let c = chan_new()
}

fn shared() {
  var count = 0
  let t = thread_start(fn() { count += 1 })
  thread_wait(t)
}

fn by_value() {
  let ts = thread_start
}

fn main() { }
//! E0400@3
//! E0318@8
//! E0317@13
//! E0302@18
