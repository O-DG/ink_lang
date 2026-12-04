// remove_tree, dir_exists, process_id. Run by tests/proc.sh in the repository directory.
fn main() {
  try make_dir("rt_top")
  try make_dir("rt_top/a")
  try make_dir("rt_top/a/b")
  try write_file("rt_top/one.txt", "1")
  try write_file("rt_top/a/two.txt", "22")
  try write_file("rt_top/a/b/three.txt", "333")
  print(Str(dir_exists("rt_top")) + " " + Str(dir_exists("rt_top/a/b")) + " " + Str(dir_exists("rt_top/one.txt")) + " " + Str(file_exists("rt_top")) + " " + Str(dir_exists("rt_none")))
  print(Str(is_ok(remove_tree("rt_top"))) + " " + Str(dir_exists("rt_top")) + " " + Str(is_err(remove_tree("rt_top"))) + " " + Str(is_err(remove_tree("../rt_x"))))
  print(Str((process_id() ?? 0) > 0))
}
