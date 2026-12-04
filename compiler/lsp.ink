// `ink lsp`: a minimal Language Server (JSON-RPC over standard input/output)
// that reports the compiler's diagnostics to editors while a file is edited.
// Supported: initialize, shutdown, exit, textDocument/didOpen, didChange (full
// text), didSave and didClose. Everything else is answered with "method not
// found" (requests) or ignored (notifications).
import "driver.ink"

// ---- JSON ---------------------------------------------------------------------

enum Json {
  Null
  Flag(Bool)
  Num(Str)                      // the number as written
  Text(Str)
  List([Json])
  Object([Str], [Json])         // keys and values, in order
}

struct JsonParser { s: Str, var p: Int, var depth: Int }

fn js_ws(jp: JsonParser) {
  while jp.p < len(jp.s) && (jp.s[jp.p] == ' ' || jp.s[jp.p] == '\n' || jp.s[jp.p] == '\r' || jp.s[jp.p] == '\t') { jp.p += 1 }
}

fn js_hex4(jp: JsonParser) -> Int! {
  if jp.p + 4 > len(jp.s) { return err("bad \\u escape") }
  var v = 0
  for i in 0..4 {
    let c = jp.s[jp.p + i]
    var d = -1
    if c >= '0' && c <= '9' { d = c - '0' }
    if c >= 'a' && c <= 'f' { d = c - 'a' + 10 }
    if c >= 'A' && c <= 'F' { d = c - 'A' + 10 }
    if d < 0 { return err("bad \\u escape") }
    v = v * 16 + d
  }
  jp.p += 4
  return ok(v)
}

fn js_utf8(out: [Int], cp: Int) {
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

fn js_string(jp: JsonParser) -> Str! {
  jp.p += 1 // opening quote
  let out: [Int] = []
  while true {
    if jp.p >= len(jp.s) { return err("unterminated string") }
    let c = jp.s[jp.p]
    jp.p += 1
    if c == '"' { return ok(from_bytes(out)) }
    if c != '\\' {
      push(out, c)
      continue
    }
    if jp.p >= len(jp.s) { return err("unterminated string") }
    let e = jp.s[jp.p]
    jp.p += 1
    if e == 'n' {
      push(out, '\n')
    } else if e == 't' {
      push(out, '\t')
    } else if e == 'r' {
      push(out, '\r')
    } else if e == 'b' {
      push(out, 8)
    } else if e == 'f' {
      push(out, 12)
    } else if e == 'u' {
      var cp = try js_hex4(jp)
      if cp >= 55296 && cp <= 56319 && jp.p + 1 < len(jp.s) && jp.s[jp.p] == '\\' && jp.s[jp.p + 1] == 'u' {
        // a surrogate pair
        jp.p += 2
        let low = try js_hex4(jp)
        if low >= 56320 && low <= 57343 { cp = 65536 + ((cp - 55296) << 10) + (low - 56320) } else { cp = 65533 }
      } else if cp >= 55296 && cp <= 57343 {
        cp = 65533
      }
      js_utf8(out, cp)
    } else {
      push(out, e) // \" \\ \/
    }
  }
}

fn js_value(jp: JsonParser) -> Json! {
  js_ws(jp)
  if jp.p >= len(jp.s) { return err("unexpected end of JSON") }
  if jp.depth > 64 { return err("JSON nested too deeply") }
  let c = jp.s[jp.p]
  if c == '"' { return ok(Json.Text(try js_string(jp))) }
  if c == '{' {
    jp.p += 1
    jp.depth += 1
    let keys: [Str] = []
    let values: [Json] = []
    js_ws(jp)
    if jp.p < len(jp.s) && jp.s[jp.p] == '}' {
      jp.p += 1
    } else {
      while true {
        js_ws(jp)
        if jp.p >= len(jp.s) || jp.s[jp.p] != '"' { return err("expected a key") }
        push(keys, try js_string(jp))
        js_ws(jp)
        if jp.p >= len(jp.s) || jp.s[jp.p] != ':' { return err("expected ':'") }
        jp.p += 1
        push(values, try js_value(jp))
        js_ws(jp)
        if jp.p < len(jp.s) && jp.s[jp.p] == ',' {
          jp.p += 1
          continue
        }
        if jp.p < len(jp.s) && jp.s[jp.p] == '}' {
          jp.p += 1
          break
        }
        return err("expected ',' or '}'")
      }
    }
    jp.depth -= 1
    return ok(Json.Object(keys, values))
  }
  if c == '[' {
    jp.p += 1
    jp.depth += 1
    let items: [Json] = []
    js_ws(jp)
    if jp.p < len(jp.s) && jp.s[jp.p] == ']' {
      jp.p += 1
    } else {
      while true {
        push(items, try js_value(jp))
        js_ws(jp)
        if jp.p < len(jp.s) && jp.s[jp.p] == ',' {
          jp.p += 1
          continue
        }
        if jp.p < len(jp.s) && jp.s[jp.p] == ']' {
          jp.p += 1
          break
        }
        return err("expected ',' or ']'")
      }
    }
    jp.depth -= 1
    return ok(Json.List(items))
  }
  let start = jp.p
  while jp.p < len(jp.s) && jp.s[jp.p] != ',' && jp.s[jp.p] != '}' && jp.s[jp.p] != ']' && jp.s[jp.p] != ' ' && jp.s[jp.p] != '\n' && jp.s[jp.p] != '\r'
    && jp.s[jp.p] != '\t' {
      jp.p += 1
    }
  let word = substr(jp.s, start, jp.p)
  if word == "null" { return ok(Json.Null) }
  if word == "true" { return ok(Json.Flag(true)) }
  if word == "false" { return ok(Json.Flag(false)) }
  if len(word) == 0 { return err("unexpected character in JSON") }
  for i in 0..len(word) {
    let d = word[i]
    if !((d >= '0' && d <= '9') || d == '-' || d == '+' || d == '.' || d == 'e' || d == 'E') { return err("unexpected text in JSON") }
  }
  return ok(Json.Num(word))
}

fn json_parse(text: Str) -> Json! {
  let jp = JsonParser(s: text, p: 0, depth: 0)
  return js_value(jp)
}

// The member `key` of an object (Json.Null if v is not an object or has no such member).
fn js_get(v: Json, key: Str) -> Json {
  match v {
    Json.Object(keys, values) {
      for i in 0..len(keys) {
        if keys[i] == key { return values[i] }
      }
    }
    _ { }
  }
  return Json.Null
}

fn js_text(v: Json) -> Str? {
  match v {
    Json.Text(s) { return some(s) }
    _ { return none }
  }
}

// A request id as JSON text ("" for a notification).
fn js_id(v: Json) -> Str {
  match v {
    Json.Num(n) { return n }
    Json.Text(s) { return json_str(s) }
    _ { return "" }
  }
}

// ---- the server ---------------------------------------------------------------

fn lsp_send(body: Str) uses io {
  write("Content-Length: " + Str(len(body)) + "\r\n\r\n" + body)
}

// Reads one message; none at end of input.
fn lsp_read() -> Str? uses io {
  var length = -1
  while true {
    match read_line() {
      none { return none }
      some(line) {
        if len(line) == 0 {
          if length >= 0 { break }
          continue
        }
        if starts_with(line, "Content-Length:") { length = parse_int(trim(substr(line, 15, len(line)))) ?? -1 }
      }
    }
  }
  // a message larger than any source file an editor would send ends the session
  // instead of making the server allocate gigabytes
  if length > 16777216 { return none }
  let body = read_bytes(length)
  if len(body) < length { return none }
  return some(body)
}

fn hex_digit(c: Int) -> Int {
  if c >= '0' && c <= '9' { return c - '0' }
  if c >= 'a' && c <= 'f' { return c - 'a' + 10 }
  if c >= 'A' && c <= 'F' { return c - 'A' + 10 }
  return -1
}

// file:///C:/dir/a%20b.ink -> C:/dir/a b.ink ; file:///home/x.ink -> /home/x.ink
fn uri_to_path(uri: Str) -> Str {
  var rest = uri
  if starts_with(rest, "file://") { rest = substr(rest, 7, len(rest)) }
  let out: [Int] = []
  var i = 0
  while i < len(rest) {
    if rest[i] == '%' && i + 2 < len(rest) && hex_digit(rest[i + 1]) >= 0 && hex_digit(rest[i + 2]) >= 0 {
      push(out, hex_digit(rest[i + 1]) * 16 + hex_digit(rest[i + 2]))
      i += 3
    } else {
      push(out, rest[i])
      i += 1
    }
  }
  // "/C:/..." is a Windows path
  if len(out) >= 3 && out[0] == '/' && out[2] == ':' {
    let trimmed: [Int] = []
    for k in 1..len(out) { push(trimmed, out[k]) }
    return from_bytes(trimmed)
  }
  return from_bytes(out)
}

// The compiler counts columns as a terminal shows them (wide characters take
// two); the protocol wants UTF-16 code units. Converts a 0-based column of
// `line_text`.
fn lsp_character(line_text: Str, col: Int) -> Int {
  var shown = 0
  var units = 0
  var i = 0
  while i < len(line_text) && shown < col {
    let b = line_text[i]
    var size = 1
    var cp = b
    if b >= 240 {
      size = 4
      cp = b & 7
    } else if b >= 224 {
      size = 3
      cp = b & 15
    } else if b >= 192 {
      size = 2
      cp = b & 31
    }
    for k in 1..size {
      if i + k < len(line_text) { cp = (cp << 6) | (line_text[i + k] & 63) }
    }
    shown += col_width(cp)
    if cp >= 65536 { units += 2 } else { units += 1 }
    i += size
  }
  return units + (col - shown) // past the end of the line: keep the distance
}

// The publishDiagnostics notification for one document.
fn lsp_diagnostics(uri: Str, text: Str) -> Str uses fs {
  let prog = load_program(uri_to_path(uri), text)
  let lines = split(text, "\n")
  let items: [Str] = []
  for d in prog.diags {
    var line = d.line - 1
    var col = d.col - 1
    var msg = d.msg
    if d.file != 1 {
      // an error in an imported file is shown at the top of this document
      var name = "?"
      if d.file >= 0 && d.file < len(prog.files) { name = prog.files[d.file] }
      msg = name + ":" + Str(d.line) + ": " + msg
      line = 0
      col = 0
    }
    if line < 0 { line = 0 }
    if col < 0 { col = 0 }
    if d.file == 1 && line < len(lines) { col = max(lsp_character(lines[line], col), 0) }
    if len(d.hint) > 0 { msg = msg + "\nhint: " + d.hint }
    push(items, "{\"range\":{\"start\":{\"line\":" + Str(line) + ",\"character\":" + Str(col) + "},\"end\":{\"line\":" + Str(line) + ",\"character\":"
      + Str(col + 1) + "}},\"severity\":1,\"code\":" + json_str(d.code) + ",\"source\":\"ink\",\"message\":" + json_str(msg) + "}")
  }
  return "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":" + json_str(uri) + ",\"diagnostics\":["
    + join(items, ",") + "]}}"
}

fn lsp_serve(version: Str) uses io, fs, env {
  while true {
    match lsp_read() {
      none { exit(0) }
      some(body) {
        match json_parse(body) {
          err(_) { lsp_send("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse error\"}}") }
          ok(msg) {
            let method = js_text(js_get(msg, "method")) ?? ""
            let id = js_id(js_get(msg, "id"))
            var rid = id // the id to answer with: a request without a usable id gets null
            if len(rid) == 0 { rid = "null" }
            let doc = js_get(js_get(msg, "params"), "textDocument")
            let uri = js_text(js_get(doc, "uri")) ?? ""
            if method == "initialize" {
              lsp_send("{\"jsonrpc\":\"2.0\",\"id\":" + rid + ",\"result\":{\"capabilities\":{\"textDocumentSync\":1},\"serverInfo\":{\"name\":\"ink\",\"version\":"
                + json_str(version) + "}}}")
            } else if method == "shutdown" {
              lsp_send("{\"jsonrpc\":\"2.0\",\"id\":" + rid + ",\"result\":null}")
            } else if method == "exit" {
              exit(0)
            } else if method == "textDocument/didOpen" {
              match js_text(js_get(doc, "text")) {
                some(text) { lsp_send(lsp_diagnostics(uri, text)) }
                none { }
              }
            } else if method == "textDocument/didChange" {
              match js_get(js_get(msg, "params"), "contentChanges") {
                Json.List(changes) {
                  if len(changes) > 0 {
                    match js_text(js_get(changes[len(changes) - 1], "text")) {
                      some(text) { lsp_send(lsp_diagnostics(uri, text)) }
                      none { }
                    }
                  }
                }
                _ { }
              }
            } else if method == "textDocument/didSave" {
              match read_file(uri_to_path(uri)) {
                ok(text) { lsp_send(lsp_diagnostics(uri, text)) }
                err(_) { }
              }
            } else if method == "textDocument/didClose" {
              lsp_send("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":" + json_str(uri) + ",\"diagnostics\":[]}}")
            } else if len(id) > 0 && len(method) > 0 {
              lsp_send("{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"error\":{\"code\":-32601,\"message\":\"method not found\"}}")
            }
          }
        }
      }
    }
  }
}
