// proc_start / proc_running / proc_wait / proc_stop. Run by tests/proc.sh with the
// path of the compiled child program (tests/proc/child.ink) as its argument.
fn main() {
  let child = args()[1]
  // two programs side by side; both are collected with their own output
  let a = try proc_start(child, ["echo", "first"], "")
  let b = try proc_start(child, ["echo", "second"], "")
  let rb = try proc_wait(b, 5000)
  let ra = try proc_wait(a, 5000)
  print(trim(ra.out) + " " + trim(rb.out) + " " + Str(ra.status) + " " + Str(rb.status))
  // standard input reaches the program
  let c = try proc_start(child, ["upper"], "shout")
  print(trim((try proc_wait(c, 5000)).out))
  // one that keeps running: seen as running, then stopped
  let s = try proc_start(child, ["sleep"], "")
  let was = proc_running(s)
  proc_stop(s)
  print(Str(was) + " " + Str(proc_running(s)) + " " + Str(is_err(proc_wait(s, 100))))
  // waiting too short stops it and reports the time limit
  let t = try proc_start(child, ["sleep"], "")
  match proc_wait(t, 200) {
    ok(_) { print("ended?") }
    err(e) { print(Str(contains(e, "timed out"))) }
  }
  // a program that does not exist, and collecting twice
  print(Str(is_err(proc_start("ink_no_such_program_here", [], ""))) + " " + Str(is_err(proc_wait(a, 10))))
  // more than fit at once: the 17th start is refused, and stopping frees the places
  let many: [Proc] = []
  var refused = 0
  for i in 0..18 {
    match proc_start(child, ["sleep"], "") {
      ok(p) { push(many, p) }
      err(_) { refused += 1 }
    }
  }
  for p in many { proc_stop(p) }
  let again = try proc_start(child, ["echo", "after"], "")
  print(Str(len(many)) + " " + Str(refused) + " " + trim((try proc_wait(again, 5000)).out))
}
