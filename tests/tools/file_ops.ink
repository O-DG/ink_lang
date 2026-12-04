// file_size, rename_file (replacing), words. Run by tests/proc.sh in a scratch directory.
fn main() uses io, fs {
  let _ = write_file("fo_a.txt", "hello")
  let _ = write_file("fo_b.txt", "old content")
  print(Str(unwrap(file_size("fo_a.txt"))) + " " + Str(unwrap(file_size("fo_b.txt"))) + " " + Str(is_err(file_size("fo_none.txt"))))
  print(Str(is_ok(rename_file("fo_a.txt", "fo_b.txt"))) + " " + Str(file_exists("fo_a.txt")) + " " + unwrap(read_file("fo_b.txt")))
  print(Str(is_ok(rename_file("fo_b.txt", "fo_c.txt"))) + " " + Str(file_exists("fo_b.txt")) + " " + unwrap(read_file("fo_c.txt")))
  print(Str(is_err(rename_file("fo_none.txt", "fo_d.txt"))) + " " + Str(is_err(rename_file("fo_c.txt", "../fo_out.txt"))) + " " + Str(file_exists("fo_c.txt")))
  let _ = remove_file("fo_c.txt")
  print(join(words("  one two\tthree\n four  "), "|") + " " + Str(len(words(""))) + " " + Str(len(words(" \n "))))
}
