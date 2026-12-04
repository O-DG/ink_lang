fn main() {
      let a = """
    first
      second
    """
  if true {
  print(a + join(["x", """
  inner
    deeper
  """], "|"))
  }
}
