// file_with closes the file when the body is done, with a value or with an error.
// Run by tests/proc.sh in the repository directory.
fn count_lines(path: Str) -> Int! uses fs {
  return file_with(path, "r", fn(f: File) -> Int! uses fs {
    var n = 0
    while is_some(file_read_line(f)) { n += 1 }
    return ok(n)
  })
}

fn first_number(path: Str) -> Int! uses fs {
  return file_with(path, "r", fn(f: File) -> Int! uses fs {
    let line = file_read_line(f) ?? ""
    match parse_int(line) {
      some(n) { return ok(n) }
      none { return err("not a number: " + line) }
    }
  })
}

fn main() {
  try write_file("fw_a.txt", "12\nx\ny\n")
  print(Str(unwrap(count_lines("fw_a.txt"))) + " " + Str(unwrap(first_number("fw_a.txt"))))
  try write_file("fw_b.txt", "abc\n")
  var failures = 0
  // more failing bodies than files may be open at once: each one must have been closed
  for i in 0..200 {
    if is_err(first_number("fw_b.txt")) { failures += 1 }
  }
  print(Str(failures) + " " + Str(is_err(count_lines("fw_none.txt"))))
  try file_with("fw_c.txt", "w", fn(f: File) -> Bool! uses fs { return file_write(f, "written") })
  print(unwrap(read_file("fw_c.txt")))
  try remove_file("fw_a.txt")
  try remove_file("fw_b.txt")
  try remove_file("fw_c.txt")
}
