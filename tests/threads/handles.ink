// Handles of the process shared by threads (sixth adversarial round): copies of one
// File closed by two threads at once, a copy of a closed File after its slot is
// reused, and a channel wait with a very large limit.
fn main() uses fs {
  for round in 0..300 {
    let f = unwrap(file_open("handles_a.txt", "w"))
    let gate: Chan<Int> = chan_new()
    let t = thread_start(fn() uses fs {
      let _ = chan_recv(gate)
      file_close(f)
    })
    chan_send(gate, 1)
    file_close(f)
    thread_wait(t)
  }
  // a copy of f closed in a thread; g takes the same slot; closing the stale copy leaves g alone
  let f = unwrap(file_open("handles_a.txt", "w"))
  let t = thread_start(fn() uses fs { file_close(f) })
  thread_wait(t)
  let g = unwrap(file_open("handles_b.txt", "w"))
  file_close(f)
  match file_write(g, "kept") {
    ok(_) { }
    err(e) { print("write failed: " + e) }
  }
  file_close(g)
  print(unwrap(read_file("handles_b.txt")))
  let _ = remove_file("handles_a.txt")
  let _ = remove_file("handles_b.txt")
  // a far-off limit is no limit
  let c: Chan<Int> = chan_new()
  let s = thread_start(fn() { chan_send(c, 5) })
  print(Str(chan_recv_for(c, 9223372036854775807) ?? -1))
  thread_wait(s)
}
