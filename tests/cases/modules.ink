// Multi-file programs: imports, env, rand and fs capabilities.
import "lib/geometry.ink"

fn main() uses io, env, rand, fs {
  let v = Vec(x: 3, y: 4)
  print(describe(v) + " . " + describe(origin()) + " = " + Str(dot(v, origin())) + " " + ORIGIN_NAME)
  print(join(args(), "|"))
  print(Str(random_int()))
  match write_file("out/note.txt", "hello file\nsecond line") {
    ok(_) { print("written") }
    err(e) { print(e) }
  }
  match read_file("out/note.txt") {
    ok(text) { print(Str(len(text)) + ": " + join(split(text, "\n"), " / ")) }
    err(e) { print(e) }
  }
  match read_file("missing.txt") {
    ok(_) { print("unexpected") }
    err(e) { print(e) }
  }
  print(Str(compare("abc", "abd")) + " " + Str(starts_with("hello", "he")) + " " + Str(ends_with("hello", "lo")) + " [" + trim("  x y \n") + "]")
  print(Str(checked_div(1, len(args()) - 3)))
}
//> (3, 4) . (0, 0) = 0 origin
//> prog|alpha|beta
//> 506381209866536711
//> written
//> 22: hello file / second line
//> read_file: cannot open 'missing.txt' (errno 44)
//> -1 true true [x y]
//trap: division by zero at lib/geometry.ink:12
