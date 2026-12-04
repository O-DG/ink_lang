// file_flush / file_sync: data written to an open file becomes visible without closing it.
// Run by tests/proc.sh in the repository directory.
fn main() {
  let f = try file_open("ff_log.txt", "a")
  try file_write(f, "one\n")
  let before = read_file("ff_log.txt") ?? "?"
  try file_flush(f)
  let after = read_file("ff_log.txt") ?? "?"
  try file_write(f, "two\n")
  try file_sync(f)
  let synced = read_file("ff_log.txt") ?? "?"
  file_close(f)
  print(Str(len(before)) + " " + Str(len(after)) + " " + Str(len(synced)) + " " + Str(is_err(file_flush(f))) + " " + Str(is_err(file_sync(f))))
  let r = try file_open("ff_log.txt", "r")
  print(Str(is_err(file_flush(r))))
  file_close(r)
  try remove_file("ff_log.txt")
}
