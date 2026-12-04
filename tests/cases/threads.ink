// Threads and channels (native programs only): values move between threads as copies.
struct Node { v: Int, var next: Node? }
struct Job { id: Int, var words: [Str] }

fn square_all(c: Chan<Int>, out: Chan<Int>) {
  while true {
    match chan_recv(c) {
      some(x) { chan_send(out, x * x) }
      none { break }
    }
  }
  chan_close(out)
}

fn main() {
  // a pipeline of two threads; a named function started through a lambda
  let a: Chan<Int> = chan_new()
  let b: Chan<Int> = chan_new()
  let t = thread_start(fn() { square_all(a, b) })
  for i in 1..6 { chan_send(a, i) }
  chan_close(a)
  var sum = 0
  while true {
    match chan_recv(b) {
      some(v) { sum += v }
      none { break }
    }
  }
  thread_wait(t)
  print("sum of squares: " + Str(sum))

  // the receiver gets a copy: changing it does not change what was sent
  let jobs: Chan<Job> = chan_new()
  let j = Job(id: 7, words: ["x"])
  chan_send(jobs, j)
  let got = unwrap(chan_recv(jobs))
  got.words = ["changed"]
  push(got.words, "too")
  print(j.words[0] + " " + got.words[0] + " " + Str(len(got.words)))

  // a cycle is copied as a cycle
  let n = Node(v: 1, next: none)
  n.next = some(Node(v: 2, next: some(n)))
  let nodes: Chan<Node> = chan_new()
  let echo = thread_start(fn() {
    let m = unwrap(chan_recv(nodes))
    chan_send(nodes, unwrap(unwrap(m.next).next))
  })
  chan_send(nodes, n)
  thread_wait(echo)
  let back = unwrap(chan_recv(nodes))
  print(Str(back.v) + " " + Str(unwrap(back.next).v) + " " + Str(unwrap(unwrap(unwrap(back.next).next).next).v))

  // many threads, each with its own heap and collector
  let results: Chan<Int> = chan_new()
  let ts: [Thread] = []
  for w in 0..12 {
    push(ts, thread_start(fn() {
      var parts: [Str] = []
      for i in 0..3000 { push(parts, Str(w * 3000 + i)) }
      chan_send(results, len(join(parts, "")))
    }))
  }
  var chars = 0
  for _ in 0..12 { chars += unwrap(chan_recv(results)) }
  for th in ts { thread_wait(th) }
  print("digits: " + Str(chars))

  // waiting with a limit, closing, counting
  let empty: Chan<Str> = chan_new()
  print(Str(is_none(chan_recv_for(empty, 10))) + " " + Str(chan_len(results)))
  chan_send(empty, "kept")
  chan_close(empty)
  print(unwrap(chan_recv(empty)) + " " + Str(is_none(chan_recv(empty))))
  // waiting on several channels at once
  let fast: Chan<Str> = chan_new()
  let slow: Chan<Str> = chan_new()
  let senders = [thread_start(fn() {
    for i in 0..3 { chan_send(fast, "f" + Str(i)) }
    chan_close(fast)
  }), thread_start(fn() {
    chan_send(slow, "s0")
    chan_close(slow)
  })]
  var from_fast = 0
  var from_slow = 0
  while true {
    match chan_recv_any([fast, slow]) {
      some(pair) {
        let (k, v) = pair
        if k == 0 { from_fast += 1 } else { from_slow += 1 }
        if len(v) != 2 { print("bad " + v) }
      }
      none { break }
    }
  }
  thread_wait_all(senders)
  let idle: Chan<Int> = chan_new()
  print(Str(from_fast) + " " + Str(from_slow) + " " + Str(is_none(chan_recv_any_for([idle], 10))))
  let quick = thread_start(fn() { })
  thread_wait(quick)
  print("done")
}
//> sum of squares: 55
//> x changed 2
//> 1 2 2
//> digits: 168890
//> true 0
//> kept true
//> 3 1 true
//> done
