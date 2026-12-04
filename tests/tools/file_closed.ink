// Nothing is read from a closed file, also not what was read ahead. Run by tests/proc.sh.
fn main() {
  try write_file("fc_two.txt", "line1\nline2\n")
  let f = try file_open("fc_two.txt", "r")
  print(file_read_line(f) ?? "<none>")
  file_close(f)
  print((file_read_line(f) ?? "<none>") + " [" + file_read(f, 100) + "]")
  let kept: [File] = []
  let n = try file_with("fc_two.txt", "r", fn(g: File) -> Int! uses fs {
    push(kept, g)
    return ok(len(file_read_line(g) ?? ""))
  })
  print(Str(n) + " " + (file_read_line(kept[0]) ?? "<none>"))
  try remove_file("fc_two.txt")
}
