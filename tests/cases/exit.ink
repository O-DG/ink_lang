fn finish(code: Int) uses io, env {
  print("leaving")
  exit(code)
}
fn main() uses io, env {
  print("start")
  if len(args()) > 0 { finish(0) }
  print("never printed")
}
//> start
//> leaving
