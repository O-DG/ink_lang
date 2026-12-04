// Development aid: prints the tokens of a file, one per line, in the same
// format as tools/dump_tokens.mjs, to compare the two lexers.
import "lexer.ink"

fn hex_bytes(s: Str) -> Str {
  let digits = "0123456789abcdef"
  let out: [Int] = []
  for i in 0..len(s) {
    push(out, digits[s[i] / 16])
    push(out, digits[s[i] % 16])
  }
  return from_bytes(out)
}

fn main() uses io, fs, env {
  let a = args()
  if len(a) < 2 {
    eprint("usage: dump_tokens file.ink")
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
        err(_) { print("ERR " + diags[0].code + " " + Str(diags[0].line) + " " + Str(diags[0].col) + " " + diags[0].msg) }
        ok(toks) {
          let out: [Str] = []
          for t in toks {
            var text = t.s
            if t.t == T_STR { text = hex_bytes(t.s) }
            if t.t == T_INT {
              text = Str(t.n)
              if t.big { text = "9223372036854775808" }
            }
            var nl = "0"
            if t.nl { nl = "1" }
            push(out, Str(t.t) + " " + text + " " + Str(t.line) + " " + Str(t.col) + " " + nl)
          }
          print(join(out, "\n"))
        }
      }
    }
  }
}
