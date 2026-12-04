// file_open "x" (create only) and file_seek. Run by tests/proc.sh in the repository directory.
fn main() {
  let _ = remove_file("fx_lock.txt")
  let a = try file_open("fx_lock.txt", "x")
  try file_write(a, "0123456789abcdef\nsecond line\n")
  file_close(a)
  match file_open("fx_lock.txt", "x") {
    ok(_) { print("second create succeeded") }
    err(e) { print(e) }
  }
  print(Str(unwrap(file_size("fx_lock.txt"))))
  let r = try file_open("fx_lock.txt", "r")
  print(file_read(r, 4))
  try file_seek(r, 10)
  print(file_read_line(r) ?? "?")
  print(file_read_line(r) ?? "?")
  try file_seek(r, 0)
  print(file_read(r, 2) + " " + Str(is_err(file_seek(r, -1))))
  try file_seek(r, 1000)
  print("[" + file_read(r, 5) + "]")
  file_close(r)
  print(Str(is_err(file_seek(r, 0))))
  try remove_file("fx_lock.txt")
}
