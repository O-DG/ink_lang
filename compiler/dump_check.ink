// Development aid: checks a program and prints its diagnostics in the same
// format as tools/dump_check.mjs, to compare the two checkers.
import "driver.ink"

fn main() uses io, fs, env {
  let a = args()
  if len(a) < 2 {
    eprint("usage: dump_check file.ink")
    exit(2)
  }
  match read_file(a[1]) {
    err(e) {
      eprint(e)
      exit(2)
    }
    ok(src) {
      let prog = load_program(a[1], src)
      if len(prog.diags) == 0 {
        print("OK")
      } else {
        let out: [Str] = []
        for d in prog.diags {
          var file = "?"
          if d.file > 0 && d.file < len(prog.files) { file = prog.files[d.file] }
          push(out, d.code + " " + file + ":" + Str(d.line) + ":" + Str(d.col) + " " + d.msg + " | " + d.hint)
        }
        print(join(out, "\n"))
      }
    }
  }
}
