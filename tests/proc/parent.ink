// Runs the helper program `child` (built from child.ink) in several ways.
// Usage: parent <path-of-child>
fn show(label: Str, r: ProcResult!) uses io {
  match r {
    ok(p) { print(label + ": status " + Str(p.status) + " out [" + p.out + "] err [" + p.err + "]") }
    err(e) { print(label + ": error: " + e) }
  }
}

fn main() uses io, env, proc {
  let a = args()
  if len(a) < 2 {
    eprint("usage: parent <child>")
    exit(2)
  }
  let child = a[1]
  let no_args: [Str] = []
  show("echo", proc_run(child, ["echo", "plain", "two words", "quote\"inside", "back\\slash\\", "", "a&b|c>d", "%PATH%", "$HOME", "한글"], "", 10000))
  show("stdin", proc_run(child, ["upper"], "hello\nworld\n", 10000))
  show("status", proc_run(child, ["exit", "7"], "", 10000))
  show("stderr", proc_run(child, ["err"], "", 10000))
  // more output than any pipe buffer holds
  match proc_run(child, ["big", "300000"], "", 20000) {
    ok(p) { print("big: status " + Str(p.status) + " bytes " + Str(len(p.out))) }
    err(e) { print("big: error: " + e) }
  }
  // a large input, echoed back
  let parts: [Str] = []
  for i in 0..20000 { push(parts, "line " + Str(i)) }
  let text = join(parts, "\n") + "\n"
  match proc_run(child, ["cat"], text, 20000) {
    ok(p) { print("cat: same " + Str(p.out == text) + " bytes " + Str(len(p.out))) }
    err(e) { print("cat: error: " + e) }
  }
  show("timeout", proc_run(child, ["spin"], "", 300))
  show("missing", proc_run(child + "-does-not-exist", no_args, "", 10000))
  show("empty name", proc_run("", no_args, "", 10000))
  show("zero byte", proc_run(child, ["a\x00b"], "", 10000))
  show("no time", proc_run(child, no_args, "", 0))
  match proc_exec(child, ["echo", "shared output"], 10000) {
    ok(status) { print("exec: status " + Str(status)) }
    err(e) { print("exec: error: " + e) }
  }
  match env_get("INK_TEST_VALUE") {
    some(v) { print("env: [" + v + "]") }
    none { print("env: not set") }
  }
  match env_get("INK_TEST_SURELY_NOT_SET") {
    some(v) { print("env2: [" + v + "]") }
    none { print("env2: not set") }
  }
}
