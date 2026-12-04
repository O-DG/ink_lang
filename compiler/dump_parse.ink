// Development aid: parses a file and prints "OK <items>" or the first error, in
// the same format as tools/dump_parse.mjs, to compare the two parsers.
import "parser.ink"

fn main() uses io, fs, env {
  let a = args()
  if len(a) < 2 {
    eprint("usage: dump_parse file.ink")
    exit(2)
  }
  match read_file(a[1]) {
    err(e) {
      eprint(e)
      exit(2)
    }
    ok(src) {
      let diags: [Diag] = []
      match lex(src, diags, 0) {
        err(_) { print("ERR " + diags[0].code + " " + Str(diags[0].line) + " " + Str(diags[0].col) + " " + diags[0].msg + " | " + diags[0].hint) }
        ok(toks) {
          match parse(toks, diags, 0, "") {
            err(_) { print("ERR " + diags[0].code + " " + Str(diags[0].line) + " " + Str(diags[0].col) + " " + diags[0].msg + " | " + diags[0].hint) }
            ok(items) { print("OK " + Str(len(items))) }
          }
        }
      }
    }
  }
}
