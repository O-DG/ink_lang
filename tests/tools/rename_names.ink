// rename_file reads a target name as the other file functions do ("./", "//", a trailing
// dot), leaves no empty file after a failed rename, and remove_file frees the name at once.
// Run by tests/proc.sh in the repository directory.
fn main() {
  try make_dir("rn_dir")
  try write_file("rn_dir/a.txt", "A")
  let r1 = rename_file("rn_dir/a.txt", "rn_dir/./b.txt")
  let r2 = rename_file("rn_dir/b.txt", "rn_dir//c.txt")
  print(Str(is_ok(r1)) + " " + Str(is_ok(r2)) + " " + (read_file("rn_dir/c.txt") ?? "?") + " " + join(list_dir("rn_dir") ?? [], ","))
  print(Str(is_err(rename_file("rn_dir/missing.txt", "rn_dir/new.txt"))) + " " + Str(file_exists("rn_dir/new.txt")))
  try remove_file("rn_dir/c.txt")
  try write_file("rn_dir/c.txt", "again")
  print(read_file("rn_dir/c.txt") ?? "?")
  try remove_tree("rn_dir")
}
