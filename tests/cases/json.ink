// The JSON functions of the standard library.
fn show(text: Str) uses io {
  match json_parse(text) {
    ok(v) { print(json_text(v)) }
    err(e) { print(e) }
  }
}

fn main() uses io {
  show("{\"name\": \"Ink\", \"version\": [0, 4, 0], \"stable\": false, \"ratio\": 0.5, \"none\": null}")
  show("  [1, -2, 3.25, 1e3, 1.5E+2, 9223372036854775807, 9223372036854775808, 0.1]  ")
  show("\"tab\\there \\\"quoted\\\" back\\\\slash \\u00e9 \\ud83d\\ude00 \\/ end\"")
  show("[]")
  show("{}")
  show("[[[]], {\"a\": {\"b\": []}}]")
  show("")
  show("[1, 2")
  show("{\"a\" 1}")
  show("[1,]")
  show("01")
  show("\"abc")
  show("nul")
  show("[1] x")
  show("\"\\ud83d\"")
  // building values and reading them back
  let doc = Json.Obj([
    JsonField(key: "id", value: Json.Int(7)),
    JsonField(key: "tags", value: Json.Arr([Json.Str("a\nb"), Json.Str("한글"), Json.Null])),
    JsonField(key: "score", value: Json.Num(12.5)),
    JsonField(key: "bad", value: Json.Num(0.0 / 0.0)),
    JsonField(key: "ok", value: Json.Bool(true))
  ])
  let text = json_text(doc)
  print(text)
  print(json_pretty(doc))
  let back = unwrap(json_parse(text))
  print(Str(json_int(unwrap(json_field(back, "id"))) ?? -1) + " " + Str(len(json_items(unwrap(json_field(back, "tags")))))
    + " " + Str(json_number(unwrap(json_field(back, "score"))) ?? 0.0) + " " + Str(json_bool(unwrap(json_field(back, "ok"))) ?? false)
    + " " + Str(is_none(json_field(back, "missing"))) + " " + Str(json_number(Json.Int(3)) ?? 0.0) + " " + (json_string(Json.Int(3)) ?? "not a string"))
  match unwrap(json_field(back, "tags")) {
    Json.Arr(items) { print(json_string(items[1]) ?? "?") }
    _ { print("not an array") }
  }
  // nesting is limited instead of exhausting the stack
  show(repeat_str("[", 300) + repeat_str("]", 300))
  print(Str(json_text(unwrap(json_parse(json_pretty(doc)))) == text))
}
//> {"name":"Ink","version":[0,4,0],"stable":false,"ratio":0.5,"none":null}
//> [1,-2,3.25,1000.0,150.0,9223372036854775807,9223372036854776000.0,0.1]
//> "tab\there \"quoted\" back\\slash é 😀 / end"
//> []
//> {}
//> [[[]],{"a":{"b":[]}}]
//> json_parse: unexpected end at byte 0
//> json_parse: expected ',' or ']' in an array at byte 5
//> json_parse: expected ':' after a field name at byte 5
//> json_parse: unexpected character at byte 3
//> json_parse: invalid number at byte 2
//> json_parse: unterminated string at byte 4
//> json_parse: unexpected text at byte 0
//> json_parse: text after the value at byte 4
//> json_parse: invalid \u escape at byte 7
//> {"id":7,"tags":["a\nb","한글",null],"score":12.5,"bad":null,"ok":true}
//> {
//>   "id": 7,
//>   "tags": [
//>     "a\nb",
//>     "한글",
//>     null
//>   ],
//>   "score": 12.5,
//>   "bad": null,
//>   "ok": true
//> }
//> 7 3 12.5 true true 3.0 not a string
//> 한글
//> json_parse: nested too deeply at byte 201
//> true
