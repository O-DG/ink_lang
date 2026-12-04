// walk_dir and path_join. Run by tests/proc.sh in the repository directory.
fn main() {
  try make_dir("wd_top")
  try make_dir("wd_top/sub")
  try make_dir("wd_top/sub/deep")
  try make_dir("wd_top/empty")
  try write_file("wd_top/b.txt", "b")
  try write_file("wd_top/a.txt", "a")
  try write_file("wd_top/sub/c.txt", "c")
  try write_file("wd_top/sub/deep/d.txt", "d")
  print(join(try walk_dir("wd_top"), " "))
  print(Str(len(walk_dir("wd_none") ?? [])) + " " + path_join("a", "b") + " " + path_join("a/", "b") + " " + path_join("", "b") + " " + path_join("a", ""))
  try remove_tree("wd_top")
}
