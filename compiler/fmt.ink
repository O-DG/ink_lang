// The Ink formatter: one canonical layout, so that code written by different
// people and tools looks the same and diffs stay small.
//
// It changes only what cannot change the meaning of a program:
//   * indentation: two spaces per level; a line is one level deeper than the
//     line that opened the innermost bracket still open (however many brackets
//     that line opened), and a line that continues a statement (starts with
//     a binary operator or `.`, outside parentheses) gets one more level
//   * no trailing whitespace, no tabs in indentation, LF line endings
//   * at most one blank line in a row, none at the start, one newline at the end
// Line breaks and the text inside a line are kept. As a safety net the result
// is lexed again and must produce exactly the same tokens.
import "lexer.ink"

fn fmt_is_space(c: Int) -> Bool { return c == ' ' || c == '\t' || c == '\r' }

fn fmt_trim(line: Str) -> Str {
  var a = 0
  var b = len(line)
  while a < b && fmt_is_space(line[a]) { a += 1 }
  while b > a && fmt_is_space(line[b - 1]) { b -= 1 }
  return substr(line, a, b)
}

fn fmt_opener(t: Token) -> Bool { return t.t == T_OP && (t.s == "{" || t.s == "(" || t.s == "[") }
fn fmt_closer(t: Token) -> Bool { return t.t == T_OP && (t.s == "}" || t.s == ")" || t.s == "]") }

// True if a line starting with token t continues the expression of the line before.
fn fmt_continues(t: Token) -> Bool {
  if t.t != T_OP { return false }
  let s = t.s
  return s == "+" || s == "*" || s == "/" || s == "%" || s == "&&" || s == "||" || s == "??" || s == "=="
    || s == "!=" || s == "<" || s == ">" || s == "<=" || s == ">=" || s == "&" || s == "|" || s == "^"
    || s == "<<" || s == ">>" || s == "+%" || s == "-%" || s == "*%" || s == "." || s == "->" || s == "="
}

fn fmt_same_tokens(a: [Token], b: [Token]) -> Bool {
  if len(a) != len(b) { return false }
  for i in 0..len(a) {
    if a[i].t != b[i].t || a[i].s != b[i].s || a[i].n != b[i].n || a[i].big != b[i].big || a[i].nl != b[i].nl { return false }
  }
  return true
}

// The formatted text of `src`, or an error if `src` cannot be lexed.
fn format_source(src: Str) -> Str! {
  let diags: [Diag] = []
  let toks = try lex(src, diags, 1)
  let lines = split(src, "\n")
  let out: [Str] = []
  let open: [Int] = []          // for every open bracket: the level of the line that opened it
  let in_block: [Bool] = []     // ... and whether it is a `{`
  let pads = [""]               // pads[n]: indentation of level n
  // lines inside a text block (after its first line) are kept exactly as they are
  let verbatim: [Bool] = [false; len(lines) + 2]
  for t in toks {
    if t.t == T_STR && t.n > 0 {
      for k in t.line + 1..t.line + t.n + 1 {
        if k <= len(lines) { verbatim[k] = true }
      }
    }
  }
  var ti = 0
  var blank_pending = false
  for li in 0..len(lines) {
    let text = fmt_trim(lines[li])
    let line_no = li + 1
    let first = ti
    while ti < len(toks) && toks[ti].t != T_EOF && toks[ti].line == line_no { ti += 1 }
    if verbatim[line_no] {
      var keep = lines[li]
      if ends_with(keep, "\r") { keep = substr(keep, 0, len(keep) - 1) }
      if blank_pending { push(out, "") }
      blank_pending = false
      push(out, keep)
      // brackets after the closing `"""` still count
      for k in first..ti {
        if fmt_opener(toks[k]) {
          var lvl = 0
          if len(open) > 0 { lvl = open[len(open) - 1] + 1 }
          push(open, lvl)
          push(in_block, toks[k].s == "{")
        }
        if fmt_closer(toks[k]) && len(open) > 0 {
          let _ = pop(open)
          let _ = pop(in_block)
        }
      }
      continue
    }
    if len(text) == 0 {
      blank_pending = len(out) > 0
      continue
    }
    if blank_pending { push(out, "") }
    blank_pending = false
    var level = 0
    if len(open) > 0 { level = open[len(open) - 1] + 1 }
    var k = first
    // closing brackets at the start of a line: back to the level of the line that opened them
    while k < ti && fmt_closer(toks[k]) {
      if len(open) > 0 {
        level = pop(open)
        let _ = pop(in_block)
      } else {
        level = 0
      }
      k += 1
    }
    if first < ti && k == first && fmt_continues(toks[first]) && (len(open) == 0 || in_block[len(open) - 1]) { level += 1 }
    // code cannot be nested deeper than the parser's limit; never indent further
    if level > 256 { level = 256 }
    while len(pads) <= level { push(pads, pads[len(pads) - 1] + "  ") }
    push(out, pads[level] + text)
    while k < ti {
      if fmt_opener(toks[k]) {
        push(open, level)
        push(in_block, toks[k].s == "{")
      }
      if fmt_closer(toks[k]) && len(open) > 0 {
        let _ = pop(open)
        let _ = pop(in_block)
      }
      k += 1
    }
  }
  if len(out) == 0 { return ok("") }
  let result = join(out, "\n") + "\n"
  let check_diags: [Diag] = []
  match lex(result, check_diags, 1) {
    err(e) { return err("internal error: formatted text does not lex (" + e + ")") }
    ok(again) {
      if !fmt_same_tokens(toks, again) { return err("internal error: formatting would change the program") }
    }
  }
  return ok(result)
}
