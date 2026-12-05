// `ink explain CODE`: what a diagnostic means and how to fix it, with a small
// program that triggers it and the corrected program. The examples are tested
// (tests/run.sh): every "Wrong" program must produce exactly that code and
// every "Right" program must compile.

struct Help { code: Str, title: Str, why: Str, wrong: Str, right: Str }

fn help_entries() -> [Help] {
  return [
    Help(code: "E0001", title: "invalid character or malformed number",
      why: "The source contains a character that is not part of the language, or a number that is not written correctly. Comments start with //.",
      wrong: "fn main() {\n  let x = 1 # one\n}",
      right: "fn main() {\n  let x = 1 // one\n}"),
    Help(code: "E0002", title: "unterminated string literal",
      why: "A string must be closed with \" on the same line. Use \\n for a line break inside a string.",
      wrong: "fn main() uses io {\n  print(\"hello)\n}",
      right: "fn main() uses io {\n  print(\"hello\")\n}"),
    Help(code: "E0003", title: "invalid escape sequence or character literal",
      why: "Inside strings and character literals only \\n \\t \\r \\0 \\\\ \\\" \\' and \\xHH are escapes. Write \\\\ for a backslash.",
      wrong: "fn main() uses io {\n  print(\"C:\\dir\")\n}",
      right: "fn main() uses io {\n  print(\"C:\\\\dir\")\n}"),
    Help(code: "E0004", title: "forbidden invisible or control character",
      why: "Invisible characters (zero-width characters, text direction overrides, control characters, a lone carriage return) are rejected everywhere, including strings and comments, because they can make code read differently from what it does. Delete the character, or write it as an escape such as \\xE2\\x80\\x8B inside a string.",
      wrong: "", right: ""),
    Help(code: "E0005", title: "integer literal out of range",
      why: "Int is a signed 64-bit integer: -9223372036854775808 to 9223372036854775807. Use Float for larger magnitudes.",
      wrong: "fn main() {\n  let x = 9223372036854775808\n}",
      right: "fn main() {\n  let x = 9223372036854775807\n}"),
    Help(code: "E0100", title: "syntax error",
      why: "The parser found a token it did not expect; the message names what was expected. Typical causes: a missing name, brace or parenthesis, or syntax from another language (Ink has no `;` requirement, no `:=`, no `=>`, no `else if` without braces).",
      wrong: "fn main() {\n  let = 1\n}",
      right: "fn main() {\n  let x = 1\n}"),
    Help(code: "E0101", title: "nested too deeply, or too large",
      why: "Code may be nested at most 256 levels (parentheses, blocks, types, long chains like a + b + c + ...), generic types may not grow without bound, and a function compiled to WebAssembly may have at most 50000 local variables. Split the expression or function into smaller functions; build long strings with join([...], \"\").",
      wrong: "", right: ""),
    Help(code: "E0200", title: "undefined name",
      why: "The name is not a variable in scope, a function, a constant or a type. Check the spelling (the hint suggests the closest name) and that the variable is declared before this line and in an enclosing block.",
      wrong: "fn main() uses io {\n  print(Str(count))\n}",
      right: "fn main() uses io {\n  let count = 3\n  print(Str(count))\n}"),
    Help(code: "E0201", title: "duplicate definition",
      why: "Two functions, types, constants, fields, variants or parameters have the same name, or a function has the name of a built-in one (len, push, pop, unwrap, panic, assert, ok, err, exit, sqrt, floor, ceil and the library's functions). Ink has no overloading: give each one its own name, such as stack_push for a push of your own type.",
      wrong: "fn area(w: Int) -> Int { return w * w }\nfn area(w: Int, h: Int) -> Int { return w * h }\nfn main() { }",
      right: "fn square_area(w: Int) -> Int { return w * w }\nfn rect_area(w: Int, h: Int) -> Int { return w * h }\nfn main() { }"),
    Help(code: "E0202", title: "shadowing is not allowed",
      why: "A variable may not reuse the name of a variable, parameter or constant that is still in scope: one name means one thing inside a function. Choose another name, or assign to the existing variable if it is declared with `var`.",
      wrong: "fn main() {\n  let x = 1\n  if x > 0 {\n    let x = 2\n  }\n}",
      right: "fn main() {\n  let x = 1\n  if x > 0 {\n    let y = 2\n  }\n}"),
    Help(code: "E0203", title: "unknown type",
      why: "The type name is not defined. Built-in types are Int, Float, Bool, Str, [T], T?, T!, Map<V> and function types fn(A) -> R.",
      wrong: "fn main() {\n  let x: Integer = 1\n}",
      right: "fn main() {\n  let x: Int = 1\n}"),
    Help(code: "E0204", title: "unknown field",
      why: "The value has no field with this name. Only structs have fields; arrays and strings use functions such as len(x), and an optional must be unwrapped first.",
      wrong: "struct Point { x: Int, y: Int }\nfn main() {\n  let p = Point(x: 1, y: 2)\n  let z = p.z\n}",
      right: "struct Point { x: Int, y: Int }\nfn main() {\n  let p = Point(x: 1, y: 2)\n  let z = p.y\n}"),
    Help(code: "E0205", title: "unknown enum variant",
      why: "The enum has no variant with this name. Variants are always written Enum.Variant.",
      wrong: "enum Color { Red, Green }\nfn main() {\n  let c = Color.Blue\n}",
      right: "enum Color { Red, Green }\nfn main() {\n  let c = Color.Green\n}"),
    Help(code: "E0206", title: "reserved name",
      why: "Names starting with two underscores belong to the compiler, and built-in types such as Map cannot be constructed directly. Use the public functions (for example map_new()).",
      wrong: "fn main() {\n  let s = __str_new(5)\n}",
      right: "fn main() {\n  let s = \"hello\"\n}"),
    Help(code: "E0207", title: "invalid import",
      why: "An import must be a relative path with '/' separators that ends in .ink, the file must exist next to the importing file, and an imported file must not define main. With `import \"x.ink\" as m` the declarations of the file are used as m.name; every import of one file must use the same module name (or none), and a module name stands for one file.",
      wrong: "import \"no_such_file.ink\"\nfn main() { }",
      right: "fn main() { }"),
    Help(code: "E0300", title: "type mismatch",
      why: "A value of one type is used where another is required. Ink never converts implicitly: convert with Float(x), Int(x), Str(x), wrap an optional with some(x), or change the declared type.",
      wrong: "fn main() {\n  let x: Float = 1\n}",
      right: "fn main() {\n  let x: Float = 1.0\n}"),
    Help(code: "E0301", title: "wrong number of arguments",
      why: "A call, type or pattern has more or fewer parts than the declaration. The hint shows the signature.",
      wrong: "fn add(a: Int, b: Int) -> Int { return a + b }\nfn main() {\n  let s = add(1)\n}",
      right: "fn add(a: Int, b: Int) -> Int { return a + b }\nfn main() {\n  let s = add(1, 2)\n}"),
    Help(code: "E0302", title: "not callable, or not a value",
      why: "Only functions and variables holding a function can be called, and a type or a built-in function cannot be used as a value.",
      wrong: "fn main() {\n  let size = len\n}",
      right: "fn main() {\n  let size = fn(xs: [Int]) -> Int { return len(xs) }\n}"),
    Help(code: "E0303", title: "operation not defined for this type",
      why: "The operator, conversion or built-in does not accept this type. Conversions are Float(Int), Int(Float), Str(Int), Str(Float) and Str(Bool); text is parsed with parse_int(s), which returns Int?.",
      wrong: "fn main() {\n  let n = Int(\"42\")\n}",
      right: "fn main() {\n  let n = parse_int(\"42\") ?? 0\n}"),
    Help(code: "E0304", title: "cannot infer a type",
      why: "An empty array [], none or err(...) carries no type of its own. Add a type annotation.",
      wrong: "fn main() {\n  let xs = []\n}",
      right: "fn main() {\n  let xs: [Int] = []\n}"),
    Help(code: "E0305", title: "unused value",
      why: "A statement throws away a result (T!), so an error could disappear unseen, or it is an expression with no effect such as `a == b`. A call may drop a plain value; a result must be handled with `try`, `match` or `unwrap`, or dropped explicitly with `let _ = ...`.",
      wrong: "fn half(x: Int) -> Int! { return ok(x / 2) }\nfn main() {\n  half(4)\n}",
      right: "fn half(x: Int) -> Int! { return ok(x / 2) }\nfn main() {\n  let _ = half(4)\n}"),
    Help(code: "E0306", title: "missing return",
      why: "A function with a return type must return a value on every path. There is no implicit return.",
      wrong: "fn sign(x: Int) -> Int {\n  if x > 0 { return 1 }\n}\nfn main() { }",
      right: "fn sign(x: Int) -> Int {\n  if x > 0 { return 1 }\n  return 0\n}\nfn main() { }"),
    Help(code: "E0307", title: "assignment to something immutable",
      why: "`let` variables, parameters, loop variables and constants cannot be assigned. Declare the variable with `var`. (Struct fields can always be assigned.)",
      wrong: "fn main() {\n  let total = 0\n  total = total + 1\n}",
      right: "fn main() {\n  var total = 0\n  total = total + 1\n}"),
    Help(code: "E0308", title: "non-exhaustive match",
      why: "A match must handle every case: every variant of an enum, some/none of an optional, ok/err of a result. Add the missing arms, or a final `_ { ... }` arm.",
      wrong: "enum Color { Red, Green }\nfn name(c: Color) -> Str {\n  match c {\n    Color.Red { return \"red\" }\n  }\n  return \"?\"\n}\nfn main() { }",
      right: "enum Color { Red, Green }\nfn name(c: Color) -> Str {\n  match c {\n    Color.Red { return \"red\" }\n    Color.Green { return \"green\" }\n  }\n}\nfn main() { }"),
    Help(code: "E0309", title: "duplicate or unreachable match arm",
      why: "The same case is handled twice, or an arm follows `_` and can never run. Remove the extra arm.",
      wrong: "fn show(x: Int?) -> Int {\n  match x {\n    some(v) { return v }\n    some(w) { return w }\n    none { return 0 }\n  }\n}\nfn main() { }",
      right: "fn show(x: Int?) -> Int {\n  match x {\n    some(v) { return v }\n    none { return 0 }\n  }\n}\nfn main() { }"),
    Help(code: "E0310", title: "break or continue outside a loop",
      why: "`break` and `continue` are only valid inside `while` or `for`. Inside an anonymous function they cannot affect a loop of the enclosing function. Use `return` to leave a function.",
      wrong: "fn main() {\n  break\n}",
      right: "fn main() {\n  while true {\n    break\n  }\n}"),
    Help(code: "E0311", title: "invalid main or pub function",
      why: "`main` takes no parameters, returns nothing, is not generic and is defined in the root file; a generic function cannot be `pub`. Read command-line arguments with args().",
      wrong: "fn main(argc: Int) { }",
      right: "fn main() uses env {\n  let a = args()\n}"),
    Help(code: "E0312", title: "nested optional",
      why: "T?? is not allowed because `none` would be ambiguous. Use a struct or an enum to express two different kinds of absence.",
      wrong: "fn main() {\n  let x: Int?? = none\n}",
      right: "fn main() {\n  let x: Int? = none\n}"),
    Help(code: "E0313", title: "constant is not a literal",
      why: "A constant must be an Int, Float, Bool or Str literal. Compute other values in a function.",
      wrong: "const LIMIT: Int = 10 * 10\nfn main() { }",
      right: "const LIMIT: Int = 100\nfn main() { }"),
    Help(code: "E0314", title: "expression has no value",
      why: "A function without a return type produces nothing, and panic(...)/exit(...) never produce a value, so they cannot be stored or passed on.",
      wrong: "fn log(x: Int) { }\nfn main() {\n  let r = log(1)\n}",
      right: "fn log(x: Int) { }\nfn main() {\n  log(1)\n}"),
    Help(code: "E0315", title: "wrong argument style",
      why: "Struct fields are always given by name and in declaration order: Name(field: value). Function arguments are always positional.",
      wrong: "struct Point { x: Int, y: Int }\nfn main() {\n  let p = Point(1, 2)\n}",
      right: "struct Point { x: Int, y: Int }\nfn main() {\n  let p = Point(x: 1, y: 2)\n}"),
    Help(code: "E0316", title: "try outside a function that returns T!",
      why: "`try e` returns the error of `e` from the current function, so that function must itself return a result type (in `main`, `try` ends the program with the error text and status 1). Otherwise handle the error with `match`.",
      wrong: "fn half(x: Int) -> Int! {\n  if x % 2 != 0 { return err(\"odd\") }\n  return ok(x / 2)\n}\nfn quarter(x: Int) -> Int {\n  let h = try half(x)\n  return h / 2\n}\nfn main() { }",
      right: "fn half(x: Int) -> Int! {\n  if x % 2 != 0 { return err(\"odd\") }\n  return ok(x / 2)\n}\nfn quarter(x: Int) -> Int! {\n  let h = try half(x)\n  return half(h)\n}\nfn main() { }"),
    Help(code: "E0317", title: "anonymous function uses a mutable variable",
      why: "Function values capture variables by value when they are created, so they may only use immutable (`let`) variables and parameters of the enclosing function. Copy the value into a `let` first, or keep shared mutable state in a struct or array.",
      wrong: "fn main() {\n  var n = 0\n  let get = fn() -> Int { return n }\n}",
      right: "fn main() {\n  var n = 0\n  let snapshot = n\n  let get = fn() -> Int { return snapshot }\n}"),
    Help(code: "E0318", title: "cannot infer a type parameter",
      why: "The type arguments of a generic function or type are inferred from the arguments and from the expected type; here nothing determines them. Add a type annotation where the result is stored.",
      wrong: "fn empty<T>() -> [T] {\n  let xs: [T] = []\n  return xs\n}\nfn main() {\n  let xs = empty()\n}",
      right: "fn empty<T>() -> [T] {\n  let xs: [T] = []\n  return xs\n}\nfn main() {\n  let xs: [Int] = empty()\n}"),
    Help(code: "E0319", title: "string interpolation is not supported",
      why: "A string literal contains `\x24{name}`. Ink does not replace that with the value of `name`; the text would be printed as it is. Build the string from its parts. To keep such text literally, write the dollar sign as \\x24.",
      wrong: "fn main() uses io {\n  let n = 3\n  print(\"n is \x24{n}\")\n}",
      right: "fn main() uses io {\n  let n = 3\n  print(\"n is \" + Str(n))\n}"),
    Help(code: "E0400", title: "missing effect",
      why: "A function may only perform input/output, file access, clock, environment, random, network, process, device or foreign-function access if its signature says so with `uses io, fs, time, env, rand, net, proc, dev, ffi`, and it needs every effect of the functions it calls. Add the effect to the signature (and to its callers), or return the data and let the caller do the I/O.",
      wrong: "fn greet(name: Str) {\n  print(\"hello \" + name)\n}\nfn main() uses io {\n  greet(\"ink\")\n}",
      right: "fn greet(name: Str) uses io {\n  print(\"hello \" + name)\n}\nfn main() uses io {\n  greet(\"ink\")\n}"),
    Help(code: "E0401", title: "unknown effect",
      why: "The effects are io, fs, time, env, rand, net, proc, dev and ffi.",
      wrong: "fn main() uses network { }",
      right: "fn main() uses io { }"),
    Help(code: "E0402", title: "effect not available for this target",
      why: "Network access (`uses net`) exists only in native programs, because WebAssembly hosts and browsers offer no sockets. Build the program without --target (C back end), or move the network code into a separate native program.",
      wrong: "", right: "")
  ]
}

fn indent_block(text: Str) -> Str {
  let lines = split(text, "\n")
  let out: [Str] = []
  for l in lines { push(out, "    " + l) }
  return join(out, "\n")
}

// The explanation of a diagnostic code, or none if the code does not exist.
fn explain(code: Str) -> Str? {
  for h in help_entries() {
    if h.code == code {
      var text = h.code + ": " + h.title + "\n\n" + h.why + "\n"
      if len(h.wrong) > 0 { text = text + "\nWrong:\n" + indent_block(h.wrong) + "\n\nRight:\n" + indent_block(h.right) + "\n" }
      return some(text)
    }
  }
  return none
}

fn help_codes() -> [Str] {
  let out: [Str] = []
  for h in help_entries() { push(out, h.code + "  " + h.title) }
  return out
}
