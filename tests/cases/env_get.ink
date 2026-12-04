// env_get: an unset variable is none on every back end; odd names are none too.
fn show(name: Str) uses io, env {
  match env_get(name) {
    some(v) { print("set: " + v) }
    none { print("none") }
  }
}

fn main() uses io, env {
  show("INK_TEST_SURELY_NOT_SET_41c7")
  show("")
  show("A=B")
  show("a\x00b")
}
//> none
//> none
//> none
//> none
