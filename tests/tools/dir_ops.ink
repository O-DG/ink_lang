// make_dir and remove_dir. Run by tests/proc.sh in the repository directory.
fn show(what: Str, r: Bool!) uses io {
  match r {
    ok(_) { print(what + ": ok") }
    err(e) { print(what + ": " + e) }
  }
}

fn main() {
  show("make", make_dir("do_dir"))
  show("again", make_dir("do_dir"))
  show("nested", make_dir("do_dir/inner"))
  show("no parent", make_dir("do_none/inner"))
  show("outside", make_dir("../do_outside"))
  try write_file("do_dir/inner/f.txt", "data")
  print(join(unwrap(list_dir("do_dir")), ",") + " " + Str(unwrap(file_size("do_dir/inner/f.txt"))))
  show("not empty", remove_dir("do_dir/inner"))
  show("a file", remove_dir("do_dir/inner/f.txt"))
  try remove_file("do_dir/inner/f.txt")
  show("inner", remove_dir("do_dir/inner"))
  show("outer", remove_dir("do_dir"))
  show("gone", remove_dir("do_dir"))
  show("up", remove_dir(".."))
  print(Str(file_exists("do_dir/inner/f.txt")))
}
