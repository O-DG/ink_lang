// Lexer: source text -> tokens.
import "diag.ink"
import "unicode.ink"

const T_INT: Int = 1
const T_FLOAT: Int = 2
const T_STR: Int = 3
const T_ID: Int = 4
const T_KW: Int = 5
const T_OP: Int = 6
const T_EOF: Int = 7

// s: identifier / keyword / operator text, Float literal text, or the bytes of
//    a string literal.  n: value of an integer or character literal.
// big: the integer literal 9223372036854775808 (only valid after unary minus).
// nl: the token is the first on its line.
struct Token { t: Int, s: Str, n: Int, big: Bool, line: Int, col: Int, nl: Bool }

fn is_keyword(w: Str) -> Bool {
  return w == "fn" || w == "let" || w == "var" || w == "if" || w == "else" || w == "while" || w == "for" || w == "in"
    || w == "return" || w == "break" || w == "continue" || w == "match" || w == "struct" || w == "enum" || w == "const"
    || w == "true" || w == "false" || w == "none" || w == "some" || w == "uses" || w == "pub" || w == "import" || w == "try"
}

fn is_id_start(c: Int) -> Bool { return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' }
fn is_digit(c: Int) -> Bool { return c >= '0' && c <= '9' }
fn is_id_char(c: Int) -> Bool { return is_id_start(c) || is_digit(c) }
fn is_hex(c: Int) -> Bool { return is_digit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') }
fn hex_val(c: Int) -> Int {
  if is_digit(c) { return c - '0' }
  if c >= 'a' && c <= 'f' { return c - 'a' + 10 }
  return c - 'A' + 10
}

// Byte at i, or 0 past the end.
fn at(src: Str, i: Int) -> Int {
  if i >= 0 && i < len(src) { return src[i] }
  return 0
}

// Length in bytes of the UTF-8 sequence starting with byte b (0 if invalid).
fn utf8_len(b: Int) -> Int {
  if b < 128 { return 1 }
  if b >= 194 && b < 224 { return 2 }
  if b >= 224 && b < 240 { return 3 }
  if b >= 240 && b < 245 { return 4 }
  return 0
}

// Code point of the UTF-8 sequence at i, or -1 if it is not valid UTF-8.
fn utf8_cp(src: Str, i: Int) -> Int {
  let b = at(src, i)
  let w = utf8_len(b)
  if w == 0 || i + w > len(src) { return -1 }
  if w == 1 { return b }
  var cp = b & (255 >> (w + 1))
  for k in 1..w {
    let c = src[i + k]
    if c < 128 || c >= 192 { return -1 }
    cp = (cp << 6) | (c & 63)
  }
  if w == 3 && (cp < 2048 || (cp >= 55296 && cp <= 57343)) { return -1 }
  if w == 4 && (cp < 65536 || cp > 1114111) { return -1 }
  return cp
}

fn utf8_encode(cp: Int, out: [Int]) {
  if cp < 128 {
    push(out, cp)
  } else if cp < 2048 {
    push(out, 192 | (cp >> 6))
    push(out, 128 | (cp & 63))
  } else if cp < 65536 {
    push(out, 224 | (cp >> 12))
    push(out, 128 | ((cp >> 6) & 63))
    push(out, 128 | (cp & 63))
  } else {
    push(out, 240 | (cp >> 18))
    push(out, 128 | ((cp >> 12) & 63))
    push(out, 128 | ((cp >> 6) & 63))
    push(out, 128 | (cp & 63))
  }
}

// Columns count UTF-16 code units, like most editors.
fn col_width(cp: Int) -> Int {
  if cp >= 65536 { return 2 }
  return 1
}

fn hex_upper(n: Int, width: Int) -> Str {
  let digits = "0123456789ABCDEF"
  let out: [Int] = []
  var v = n
  while v > 0 {
    push(out, digits[v % 16])
    v = v / 16
  }
  while len(out) < width { push(out, '0') }
  let rev: [Int] = []
  var i = len(out) - 1
  while i >= 0 {
    push(rev, out[i])
    i -= 1
  }
  return from_bytes(rev)
}

fn is_op2(a: Int, b: Int) -> Bool {
  if b == '%' { return a == '+' || a == '-' || a == '*' }
  if b == '=' { return a == '=' || a == '!' || a == '<' || a == '>' || a == '+' || a == '-' || a == '*' || a == '/' || a == '%' }
  if a == '&' && b == '&' { return true }
  if a == '|' && b == '|' { return true }
  if a == '<' && b == '<' { return true }
  if a == '>' && b == '>' { return true }
  if a == '-' && b == '>' { return true }
  if a == '.' && b == '.' { return true }
  if a == '?' && b == '?' { return true }
  return false
}

fn is_op1(c: Int) -> Bool {
  return c == '+' || c == '-' || c == '*' || c == '/' || c == '%' || c == '<' || c == '>' || c == '=' || c == '!'
    || c == '&' || c == '|' || c == '^' || c == '(' || c == ')' || c == '{' || c == '}' || c == '[' || c == ']'
    || c == ',' || c == ':' || c == '.' || c == ';' || c == '?'
}

// Rejects characters that can make source text display differently from how it
// is compiled ("Trojan Source") or hide content: invisible and format
// characters, lone CR, invalid UTF-8. Applies to comments and strings too.
fn check_characters(src: Str, start: Int, diags: [Diag], file: Int) -> Bool! {
  let forbidden = uc_forbidden_ranges()
  let pict = uc_pictograph_ranges()
  let emoji = uc_emoji_ranges()
  let n = len(src)
  var line = 1
  var col = 1
  if start > 0 { col = 2 }
  var k = start
  var prev = 0
  while k < n {
    let cp = utf8_cp(src, k)
    let here = Pos(line: line, col: col, file: file)
    if cp < 0 {
      return fail(diags, "E0004", "invalid UTF-8 in source", here, "save the file as UTF-8")
    }
    let nk = k + utf8_len(src[k])
    if cp == 13 && at(src, nk) != 10 {
      return fail(diags, "E0004", "carriage return (CR) that is not part of a CRLF line ending", here, "use LF or CRLF line endings")
    }
    var next = 0
    var after_next = 0
    if nk < n {
      next = max(utf8_cp(src, nk), 0)
      let nk2 = nk + max(utf8_len(src[nk]), 1)
      if nk2 < n { after_next = max(utf8_cp(src, nk2), 0) }
    }
    // U+FE0F and U+200D are accepted only where they change what is displayed:
    // after a text-style pictograph or in a keycap; joining emoji into one glyph.
    var emoji_part = false
    if cp == 65039 {
      let keycap = (is_digit(prev) || prev == '#' || prev == '*') && next == 8419
      emoji_part = (uc_in(pict, prev) && !uc_in(emoji, prev)) || keycap
    } else if cp == 8205 {
      let prev_ok = uc_in(emoji, prev) || prev == 65039 || (prev >= 127995 && prev <= 127999)
      let next_ok = next != 0 && (uc_in(emoji, next) || (uc_in(pict, next) && after_next == 65039))
      emoji_part = prev_ok && next_ok
    }
    if !emoji_part && uc_in(forbidden, cp) {
      return fail(diags, "E0004", "forbidden control/invisible character U+" + hex_upper(cp, 4) + " in source", here,
        "remove it, or write it inside a string literal as a \\u{...} escape")
    }
    if cp == 10 {
      line += 1
      col = 1
    } else {
      col += col_width(cp)
    }
    prev = cp
    k = nk
  }
  return ok(true)
}

fn tok(t: Int, s: Str, n: Int, line: Int, col: Int, nl: Bool) -> Token {
  return Token(t: t, s: s, n: n, big: false, line: line, col: col, nl: nl)
}

// Value of an integer literal's digits in the given base. The magnitude is
// accumulated as a negative number so that 2^63 can be represented.
// Returns none if the literal is larger than 2^63.
fn int_digits(text: Str, base: Int) -> Int? {
  var neg = 0
  for i in 0..len(text) {
    let d = hex_val(text[i])
    if neg < (-9223372036854775808 + d) / base { return none }
    neg = neg * base - d
  }
  return some(neg)
}

fn lex(src: Str, diags: [Diag], file: Int) -> [Token]! {
  let n = len(src)
  var i = 0
  var col = 1
  // tolerate a leading byte order mark
  if n >= 3 && src[0] == 239 && src[1] == 187 && src[2] == 191 {
    i = 3
    col = 2
  }
  let checked = try check_characters(src, i, diags, file)
  assert(checked, "unreachable")
  let toks: [Token] = []
  var line = 1
  var nl = true
  while i < n {
    let c = src[i]
    if c == '\n' {
      i += 1
      line += 1
      col = 1
      nl = true
      continue
    }
    if c == ' ' || c == '\t' || c == '\r' {
      i += 1
      col += 1
      continue
    }
    if c == '/' && at(src, i + 1) == '/' {
      while i < n && src[i] != '\n' { i += 1 }
      continue
    }
    let here = Pos(line: line, col: col, file: file)
    if is_id_start(c) {
      var j = i + 1
      while j < n && is_id_char(src[j]) { j += 1 }
      let w = substr(src, i, j)
      var kind = T_ID
      if is_keyword(w) { kind = T_KW }
      push(toks, tok(kind, w, 0, line, col, nl))
      nl = false
      col += j - i
      i = j
      continue
    }
    if is_digit(c) {
      var j = i
      var is_float = false
      var base = 10
      let digits: [Int] = []
      let c1 = at(src, i + 1)
      if c == '0' && (c1 == 'x' || c1 == 'b') {
        if c1 == 'x' { base = 16 } else { base = 2 }
        j = i + 2
        while j < n && ((base == 16 && is_hex(src[j])) || (base == 2 && (src[j] == '0' || src[j] == '1')) || src[j] == '_') {
          if src[j] != '_' { push(digits, src[j]) }
          j += 1
        }
        if len(digits) == 0 { return fail(diags, "E0001", "malformed integer literal", here, "") }
      } else {
        while j < n && (is_digit(src[j]) || src[j] == '_') {
          if src[j] != '_' { push(digits, src[j]) }
          j += 1
        }
        if at(src, j) == '.' && is_digit(at(src, j + 1)) {
          is_float = true
          push(digits, '.')
          j += 1
          while j < n && (is_digit(src[j]) || src[j] == '_') {
            if src[j] != '_' { push(digits, src[j]) }
            j += 1
          }
        }
        if at(src, j) == 'e' || at(src, j) == 'E' {
          var k = j + 1
          if at(src, k) == '+' || at(src, k) == '-' { k += 1 }
          if is_digit(at(src, k)) {
            is_float = true
            while k < n && is_digit(src[k]) { k += 1 }
            for m in j..k { push(digits, src[m]) }
            j = k
          }
        }
      }
      if j < n && is_id_start(src[j]) {
        return fail(diags, "E0001", "malformed number literal", here, "separate the number from the following identifier")
      }
      let text = from_bytes(digits)
      if is_float {
        push(toks, tok(T_FLOAT, text, 0, line, col, nl))
      } else {
        match int_digits(text, base) {
          none { return fail(diags, "E0005", "integer literal out of range for Int (64-bit signed)", here, "") }
          some(neg) {
            if neg == -9223372036854775808 {
              push(toks, Token(t: T_INT, s: "", n: neg, big: true, line: line, col: col, nl: nl))
            } else {
              // the spelling is kept: `t.0` must be written as a plain decimal number
              push(toks, tok(T_INT, substr(src, i, j), 0 - neg, line, col, nl))
            }
          }
        }
      }
      nl = false
      col += j - i
      i = j
      continue
    }
    if c == '"' && at(src, i + 1) == '"' && at(src, i + 2) == '"' {
      // A text block: `"""` at the end of a line, the lines of the text, and `"""` on a line of
      // its own. The indentation of the closing `"""` is taken off every line; nothing in it is
      // an escape. The token's `n` is the number of lines it adds, for the formatter.
      var j = i + 3
      while j < n && (src[j] == ' ' || src[j] == '\t' || src[j] == '\r') { j += 1 }
      if j < n && src[j] != '\n' {
        return fail(diags, "E0002", "a text block starts with `\"\"\"` at the end of a line", here,
          "put the text on the next lines and the closing `\"\"\"` on a line of its own; for a short text use \"...\"")
      }
      let body: [Str] = []
      var close_at = -1
      var indent = ""
      var p = j + 1
      while p < n && close_at < 0 {
        var e = p
        while e < n && src[e] != '\n' { e += 1 }
        var raw = substr(src, p, e)
        if ends_with(raw, "\r") { raw = substr(raw, 0, len(raw) - 1) }
        var w = 0
        while w < len(raw) && (raw[w] == ' ' || raw[w] == '\t') { w += 1 }
        // the closing `"""` begins its line; what follows it is code (`)`, `,`, ...), so a text
        // line such as `"""quoted"""` (a letter, digit, `_` or `"` right after) stays text
        var after = ' '
        if w + 3 < len(raw) { after = raw[w + 3] }
        let closes = !(is_id_start(after) || (after >= '0' && after <= '9') || after == '"')
        if w + 3 <= len(raw) && raw[w] == '"' && raw[w + 1] == '"' && raw[w + 2] == '"' && closes {
          close_at = p + w
          indent = substr(raw, 0, w)
        } else {
          push(body, raw)
          p = e + 1
        }
      }
      if close_at < 0 {
        return fail(diags, "E0002", "unterminated text block", here, "end it with `\"\"\"` on a line of its own")
      }
      let parts: [Str] = []
      for k, text in body {
        if len(trim(text)) == 0 {
          push(parts, "")
        } else if starts_with(text, indent) {
          push(parts, substr(text, len(indent), len(text)))
        } else {
          return fail(diags, "E0002", "a line of this text block is indented less than its closing `\"\"\"`",
            Pos(line: line + k + 1, col: 1, file: file), "indent every line at least as far as the closing `\"\"\"`, which marks where the text starts")
        }
      }
      push(toks, tok(T_STR, join(parts, "\n"), len(body) + 1, line, col, nl))
      nl = false
      line += len(body) + 1
      i = close_at + 3
      col = 1 + len(indent) + 3
      continue
    }
    if c == '"' {
      let bytes: [Int] = []
      var j = i + 1
      var units = 1 // columns consumed so far, for error positions inside the literal
      while true {
        if j >= n || src[j] == '\n' {
          return fail(diags, "E0002", "unterminated string literal", here, "close the string with \" on the same line; use \\n for newlines")
        }
        let ch = src[j]
        if ch == '"' {
          j += 1
          units += 1
          break
        }
        if ch == '\\' {
          let e = at(src, j + 1)
          let epos = Pos(line: line, col: col + units, file: file)
          if e == 'n' {
            push(bytes, 10)
            j += 2
            units += 2
          } else if e == 't' {
            push(bytes, 9)
            j += 2
            units += 2
          } else if e == 'r' {
            push(bytes, 13)
            j += 2
            units += 2
          } else if e == '0' {
            push(bytes, 0)
            j += 2
            units += 2
          } else if e == '\\' {
            push(bytes, 92)
            j += 2
            units += 2
          } else if e == '"' {
            push(bytes, 34)
            j += 2
            units += 2
          } else if e == 'x' {
            if !(is_hex(at(src, j + 2)) && is_hex(at(src, j + 3))) {
              return fail(diags, "E0003", "invalid \\x escape; expected two hex digits", epos, "")
            }
            push(bytes, hex_val(src[j + 2]) * 16 + hex_val(src[j + 3]))
            j += 4
            units += 4
          } else if e == 'u' {
            // \u{H} with 1 to 6 hex digits
            var k = j + 3
            var cp = 0
            var count = 0
            var valid = at(src, j + 2) == '{'
            while valid && count < 6 && is_hex(at(src, k)) {
              cp = cp * 16 + hex_val(src[k])
              k += 1
              count += 1
            }
            if !valid || count == 0 || at(src, k) != '}' {
              return fail(diags, "E0003", "invalid \\u escape; expected \\u{HEX}", epos, "")
            }
            if cp > 1114111 || (cp >= 55296 && cp <= 57343) {
              return fail(diags, "E0003", "invalid unicode scalar value in \\u escape", epos, "")
            }
            utf8_encode(cp, bytes)
            units += k + 1 - j
            j = k + 1
          } else {
            var shown = ""
            if j + 1 < n && e != '\n' { shown = substr(src, j + 1, j + 1 + max(utf8_len(e), 1)) }
            return fail(diags, "E0003", "invalid escape sequence \\" + shown, epos, "valid escapes: \\n \\t \\r \\0 \\\\ \\\" \\xHH \\u{HEX}")
          }
          continue
        }
        if ch == '$' && at(src, j + 1) == '{' {
          // `${name}`: what string interpolation looks like elsewhere; here it would be printed as it is
          var q = j + 2
          while is_id_start(at(src, q)) || (q > j + 2 && ((at(src, q) >= '0' && at(src, q) <= '9') || at(src, q) == '.')) { q += 1 }
          if q > j + 2 && at(src, q) == '}' {
            let name = substr(src, j + 2, q)
            return fail(diags, "E0319", "this text contains `\x24{" + name + "}`, but Ink has no string interpolation: it would be printed as it is",
              Pos(line: line, col: col + units, file: file),
              "join the parts: \"...\" + Str(" + name + ") + \"...\" (no Str() if it is already a Str); to keep the text literally, write the dollar sign as \\x24")
          }
        }
        // ordinary character: copy its bytes
        let w = max(utf8_len(ch), 1)
        for m in j..j + w { push(bytes, src[m]) }
        units += col_width(utf8_cp(src, j))
        j += w
      }
      push(toks, tok(T_STR, from_bytes(bytes), 0, line, col, nl))
      nl = false
      col += units
      i = j
      continue
    }
    if c == '\'' {
      // character literal: an Int holding one ASCII byte, e.g. 'a' == 97
      var v = 0
      var j = i
      if at(src, i + 1) == '\\' {
        let e = at(src, i + 2)
        if e == 'x' && is_hex(at(src, i + 3)) && is_hex(at(src, i + 4)) {
          v = hex_val(src[i + 3]) * 16 + hex_val(src[i + 4])
          j = i + 5
        } else if e == 'n' || e == 't' || e == 'r' || e == '0' || e == '\\' || e == '\'' || e == '"' {
          if e == 'n' { v = 10 } else if e == 't' { v = 9 } else if e == 'r' { v = 13 } else if e == '0' { v = 0 } else { v = e }
          j = i + 3
        } else {
          return fail(diags, "E0003", "invalid escape sequence in character literal", here, "valid escapes: \\n \\t \\r \\0 \\\\ \\' \\xHH")
        }
      } else {
        v = at(src, i + 1)
        j = i + 2
        if !(v >= 32 && v < 127) || v == '\'' {
          return fail(diags, "E0001", "invalid character literal", here, "character literals hold one ASCII byte, e.g. 'a'; use a string for other text")
        }
      }
      if at(src, j) != '\'' {
        return fail(diags, "E0001", "unterminated character literal", here, "character literals hold exactly one ASCII byte, e.g. 'a'; strings use double quotes")
      }
      j += 1
      push(toks, tok(T_INT, "", v, line, col, nl))
      nl = false
      col += j - i
      i = j
      continue
    }
    if (c == '+' || c == '-') && at(src, i + 1) == c && i > 0 && (is_id_start(src[i - 1]) || (src[i - 1] >= '0' && src[i - 1] <= '9') || src[i - 1] == ']' || src[i - 1] == ')') {
      // `x++` / `x--` at the end of a statement (what follows is not an operand)
      var q = i + 2
      while at(src, q) == ' ' || at(src, q) == '\t' { q += 1 }
      let after = at(src, q)
      if q >= n || after == '\n' || after == '\r' || after == '}' || after == ';' || after == '/' {
        var step = "x += 1"
        if c == '-' { step = "x -= 1" }
        return fail(diags, "E0100", "there is no `" + substr(src, i, i + 2) + "` operator", here, "write `" + step + "`")
      }
    }
    if is_op2(c, at(src, i + 1)) {
      push(toks, tok(T_OP, substr(src, i, i + 2), 0, line, col, nl))
      nl = false
      i += 2
      col += 2
      continue
    }
    if is_op1(c) {
      push(toks, tok(T_OP, substr(src, i, i + 1), 0, line, col, nl))
      nl = false
      i += 1
      col += 1
      continue
    }
    if c > 127 {
      return fail(diags, "E0001", "unexpected non-ASCII character '" + substr(src, i, i + max(utf8_len(c), 1)) + "'", here,
        "identifiers and operators are ASCII-only; non-ASCII text is allowed only in strings and comments")
    }
    var char_hint = ""
    if c == '~' { char_hint = "there is no `~` operator: write `x ^ -1` for the complement of x" }
    return fail(diags, "E0001", "unexpected character '" + substr(src, i, i + 1) + "'", here, char_hint)
  }
  push(toks, tok(T_EOF, "", 0, line, col, true))
  return ok(toks)
}
