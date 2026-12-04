// Many threads sending many values through shared channels while every thread's
// collector runs (with -DINK_GC_STRESS it runs before every allocation).
struct Msg { from: Int, n: Int, text: Str, var parts: [Int] }

fn main() {
  let rounds = 400
  let inbox: Chan<Msg> = chan_new()
  let replies: Chan<Int> = chan_new()
  let ts: [Thread] = []
  // four producers
  for w in 0..4 {
    push(ts, thread_start(fn() {
      for i in 0..rounds {
        chan_send(inbox, Msg(from: w, n: i, text: "w" + Str(w) + ":" + Str(i), parts: [i, i + 1, i + 2]))
      }
    }))
  }
  // two consumers taking from the same channel
  for _ in 0..2 {
    push(ts, thread_start(fn() {
      var total = 0
      while true {
        match chan_recv(inbox) {
          some(m) {
            if m.text != "w" + Str(m.from) + ":" + Str(m.n) { panic("damaged message " + m.text) }
            total += m.parts[0] + m.parts[1] + m.parts[2]
          }
          none { break }
        }
      }
      chan_send(replies, total)
    }))
  }
  for k in 0..4 { thread_wait(ts[k]) }
  chan_close(inbox)
  let total = unwrap(chan_recv(replies)) + unwrap(chan_recv(replies))
  for k in 4..6 { thread_wait(ts[k]) }
  // thread slots are given back when waited for: start more than the limit in turns
  for _ in 0..300 { thread_wait(thread_start(fn() { })) }
  // channels are given back when closed and empty
  for _ in 0..5000 {
    let c: Chan<Int> = chan_new()
    chan_send(c, 1)
    let _ = chan_recv(c)
    chan_close(c)
  }
  print(Str(total) + " " + Str(4 * (3 * (rounds * (rounds - 1) / 2) + 3 * rounds)))
}
