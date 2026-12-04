// Text blocks: several lines, the closing indentation removed, no escapes, blank lines kept.
fn help() -> Str {
  return """
    usage: tool [--verbose] FILE
      reads FILE and prints a summary

    a backslash \n stays, and so do "quotes"
    """
}

fn main() {
  let h = help()
  let ls = lines(h)
  print(Str(len(ls)) + " [" + ls[0] + "] [" + ls[1] + "] [" + ls[2] + "] " + Str(contains(h, "\\n")) + " " + Str(ends_with(h, "\"quotes\"")))
  let flat = """
x
"""
  let json = """
      {"a": [1, 2]}
      """
  print(flat + "|" + Str(len(flat)) + "|" + json + "|" + Str(json_int(unwrap(json_field(unwrap(json_parse(json)), "a")) ) == none))
  print(Str(len("""
  """)))
}
//> 4 [usage: tool [--verbose] FILE] [  reads FILE and prints a summary] [] true true
//> x|1|{"a": [1, 2]}|true
//> 0
