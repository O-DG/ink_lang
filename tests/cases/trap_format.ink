// too few values for the places of a template
fn main() uses io {
  print(format("{} and {}", ["one"]))
}
//trap: panic at line 3: format: more places than values in "{} and {}"
