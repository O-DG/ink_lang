// Diagnostics shared by all compiler phases.
//
// Errors are reported by pushing a Diag and returning an `err` result, which
// callers propagate with `try` up to the point that recovers (a statement, a
// declaration, or the whole file).

struct Pos { line: Int, col: Int, file: Int }

struct Diag { code: Str, var msg: Str, file: Int, line: Int, col: Int, hint: Str }

// Records a diagnostic and returns an error result of whatever type the caller needs.
fn fail<T>(diags: [Diag], code: Str, msg: Str, pos: Pos, hint: Str) -> T! {
  push(diags, Diag(code: code, msg: msg, file: pos.file, line: pos.line, col: pos.col, hint: hint))
  return err(code)
}

fn diag_before(a: Diag, b: Diag) -> Bool {
  if a.line != b.line { return a.line < b.line }
  return a.col < b.col
}

// Stable sort by position (insertion sort; diagnostics are few).
fn sort_diags(ds: [Diag]) {
  for i in 1..len(ds) {
    let d = ds[i]
    var j = i
    while j > 0 && diag_before(d, ds[j - 1]) {
      ds[j] = ds[j - 1]
      j -= 1
    }
    ds[j] = d
  }
}

// JSON string literal for s.
fn json_str(s: Str) -> Str {
  let out: [Int] = ['"']
  for i in 0..len(s) {
    let c = s[i]
    if c == '"' || c == '\\' {
      push(out, '\\')
      push(out, c)
    } else if c == '\n' {
      push(out, '\\')
      push(out, 'n')
    } else if c == '\t' {
      push(out, '\\')
      push(out, 't')
    } else if c == '\r' {
      push(out, '\\')
      push(out, 'r')
    } else if c < 32 {
      let hex = "0123456789abcdef"
      push(out, '\\')
      push(out, 'u')
      push(out, '0')
      push(out, '0')
      push(out, hex[c / 16])
      push(out, hex[c % 16])
    } else {
      push(out, c)
    }
  }
  push(out, '"')
  return from_bytes(out)
}

fn diag_json(d: Diag, files: [Str]) -> Str {
  var hint = "null"
  if len(d.hint) > 0 { hint = json_str(d.hint) }
  var file = "null"
  if d.file >= 0 && d.file < len(files) { file = json_str(files[d.file]) }
  return "{ \"code\": " + json_str(d.code) + ", \"severity\": \"error\", \"message\": " + json_str(d.msg)
    + ", \"file\": " + file + ", \"line\": " + Str(d.line) + ", \"col\": " + Str(d.col) + ", \"hint\": " + hint + " }"
}

// Line `n` (1-based) of text, without its line terminator.
fn source_line(text: Str, n: Int) -> Str? {
  var line = 1
  var start = 0
  for i in 0..len(text) {
    if text[i] == '\n' {
      if line == n { return some(strip_cr(substr(text, start, i))) }
      line += 1
      start = i + 1
    }
  }
  if line == n { return some(strip_cr(substr(text, start, len(text)))) }
  return none
}

fn strip_cr(s: Str) -> Str {
  if len(s) > 0 && s[len(s) - 1] == '\r' { return substr(s, 0, len(s) - 1) }
  return s
}

fn spaces(n: Int) -> Str {
  let b: [Int] = []
  for i in 0..n { push(b, ' ') }
  return from_bytes(b)
}

fn pad_left(s: Str, width: Int) -> Str {
  if len(s) >= width { return s }
  return spaces(width - len(s)) + s
}

// Human-readable form of a diagnostic, with the offending source line.
fn diag_text(d: Diag, files: [Str], texts: [Str]) -> Str {
  var file = "?"
  if d.file >= 0 && d.file < len(files) { file = files[d.file] }
  var out = file + ":" + Str(d.line) + ":" + Str(d.col) + ": error[" + d.code + "]: " + d.msg
  if d.line > 0 && d.file >= 0 && d.file < len(texts) {
    match source_line(texts[d.file], d.line) {
      some(text) {
        out = out + "\n  " + pad_left(Str(d.line), 4) + " | " + text
        out = out + "\n       | " + spaces(max(0, d.col - 1)) + "^"
      }
      none { }
    }
  }
  if len(d.hint) > 0 { out = out + "\n  hint: " + d.hint }
  return out
}
