// On a 32-bit target a huge [v; n] must trap cleanly (the size computation
// wrapped there and wrote past a heap block; eleventh review). Run by tests/cross.sh.
fn main() uses io {
  let keep = ["victim-string-one", "victim-string-two"]
  print("before: " + keep[0])
  let xs = [7; 536870913]
  print("len " + Str(len(xs)))
  print("after: " + keep[0])
}
//> before: victim-string-one
//trap: out of memory
