# Ink 0.8 Language Reference

This document is the complete definition of Ink 0.8. It is written to fit in a
single model context: an AI (or a person) that has read this file knows the whole
language. There are no features that are not described here.

Ink is a small, statically typed, memory-safe language that compiles to
WebAssembly (and, for hosts without WebAssembly GC, to JavaScript). Its design
rules are:

1. **One way to write each thing.** Small, regular grammar; no overloading, no
   implicit conversions, no hidden control flow, no operator precedence traps.
2. **Nothing undefined.** Every operation either produces its documented result
   or stops the program with a precise error ("trap"). There is no undefined
   behaviour, no null, no uninitialized memory, no exceptions.
3. **No ambient authority.** A function can only perform I/O if its signature says
   so (`uses io`). A compiled program can only reach the host through the
   capabilities it declares, and the host can refuse them.
4. **Machine-readable feedback.** Every compiler error has a stable code, a
   position and a concrete fix hint (`ink check --json`).

## 1. A complete example

```ink
// Comments start with // and run to the end of the line.
struct Account { owner: Str, balance: Int }         // fields can be assigned: a.balance += 1

enum Command {
  Deposit(Int)
  Withdraw(Int)
  Close
}

fn apply(acct: Account, cmd: Command) -> Int! {      // Int! = "Int or an error"
  match cmd {
    Command.Deposit(n) { acct.balance += n }
    Command.Withdraw(n) {
      if n > acct.balance { return err("insufficient funds") }
      acct.balance -= n
    }
    Command.Close { acct.balance = 0 }
  }
  return ok(acct.balance)
}

fn main() uses io {                                  // `uses io` allows printing
  let acct = Account(owner: "kim", balance: 100)
  let cmds = [Command.Deposit(50), Command.Withdraw(500), Command.Close]
  for c in cmds {
    match apply(acct, c) {
      ok(b) { print("balance: " + Str(b)) }
      err(e) { print("error: " + e) }
    }
  }
}
```

## 2. Lexical rules

- Source files are UTF-8. Identifiers, keywords and operators are ASCII only:
  `[A-Za-z_][A-Za-z0-9_]*`. Non-ASCII text may appear only in comments and
  string literals.
- Invisible and direction-changing Unicode characters are rejected everywhere,
  including comments and strings (error `E0004`): bidi controls, zero-width and
  other format characters, variation selectors, tag characters, private-use and
  unassigned code points, lone surrogates, and control characters other than
  tab and newline. Write them as `\u{...}` inside a string if needed.
- Lines end with LF or CRLF. A carriage return on its own is an error.
- Keywords: `fn let var if else while for in return break continue match struct
  enum const true false none some uses pub import try`.
- Names starting with `__` are reserved.
- There are no statement terminators. A newline matters in exactly two places:
  a `(` or `[` at the start of a line never continues the previous expression,
  and `return` takes a value only if it starts on the same line. A `;` may be
  used to separate statements on one line.

Literals:

| Kind | Examples | Type |
|---|---|---|
| Integer | `42` `1_000_000` `0xff` `0b1010` | `Int` |
| Character | `'a'` `'\n'` `'\x41'` | `Int` (one ASCII byte: `'a' == 97`) |
| Float | `3.14` `1e9` `2.5e-3` (needs `.` or exponent) | `Float` |
| String | `"hi\n"` | `Str` |
| Boolean | `true` `false` | `Bool` |

String escapes: `\n \t \r \0 \\ \" \xHH \u{HEX}`. A `"..."` string cannot span lines.

A text block spans lines. It starts with `"""` at the end of a line and ends with
`"""` at the start of a line (after its indentation; code such as `)` may follow
it, but not a letter, digit or `"`, so a text line may begin with `"""word`); the indentation of the closing `"""` is removed from
every line, and nothing inside is an escape (a backslash is a backslash):

```ink
let usage = """
  usage: tool [--verbose] FILE
    reads FILE and prints a summary
  """
// usage == "usage: tool [--verbose] FILE\n  reads FILE and prints a summary"
```

There is no line end after the last line (add `+ "\n"` if one is wanted), and a
line of the block may not be indented less than the closing `"""`.

## 3. Types

| Type | Meaning |
|---|---|
| `Int` | 64-bit signed integer |
| `Float` | 64-bit IEEE-754 float |
| `Bool` | `true` / `false` |
| `Str` | immutable byte string (normally UTF-8) |
| `[T]` | growable array of `T` (reference type) |
| `T?` | optional: `some(value)` or `none` |
| `T!` | result: `ok(value)` or `err(message)` where the message is a `Str` |
| `fn(A, B) -> R` | function value; `fn(A) uses io` for one with effects and no result |
| `(T)` | parentheses group a type: `(fn() -> Int)?` is an optional function, while `fn() -> Int?` is a function returning `Int?` |
| struct name | record with named fields (reference type) |
| enum name | tagged union (sum type) |
| `Name<A, B>` | a generic struct or enum applied to type arguments |
| `Map<V>` | built-in ordered map from `Str` keys to `V` (section 10) |

There is no null, no pointers and no implicit `any`. `T??` is not allowed.

**Reference semantics.** Arrays and structs are references: assigning or passing
them does not copy, and mutations are visible through every reference.
`Int`, `Float`, `Bool`, `Str`, enums, optionals, results and function values are
immutable values.

**No implicit conversions.** `1 + 2.0` is an error. Convert explicitly:

| Conversion | Result |
|---|---|
| `Float(i)` | Int to Float |
| `Int(f)` | Float to Int, truncating toward zero; traps on NaN or out of range |
| `Str(x)` | Int, Float or Bool to text (`Str(1.0)` is `"1.0"`; Floats print as the shortest text that reads back exactly) |
| `parse_int(s)` | `Str` to `Int?` (`none` if not a valid 64-bit decimal integer) |
| `parse_float(s)` | `Str` to `Float?` (`none` if not a decimal number); the nearest `Float`, so `parse_float(Str(x))` gives back `x` |

## 4. Declarations (top level only)

```ink
import "lib/util.ink"                     // see "Files" below

const LIMIT: Int = 100                    // literal constants only

struct Point { x: Float, y: Float }       // fields can be assigned (`var` before a field is accepted, not needed)...
struct Counter { var n: Int, label: Str } // ...unless marked `var`

enum Color { Red, Green, Blue }           // variants separated by `,` or newlines
enum Shape { Circle(Float), Rect(Float, Float), Empty }

fn add(a: Int, b: Int) -> Int { return a + b }
fn log(msg: Str) uses io { print(msg) }   // no `-> Type` means "returns nothing"
pub fn exported(x: Int) -> Int { return x * 2 }   // `pub` exports from the compiled module
```

- Declaration order does not matter; functions and types may be mutually recursive.
- Parameter and return types are always written out. Local variable types are inferred.
- `fn main()` is the entry point: no parameters, no return type.
- A function with a return type must `return` on every path (error `E0306`).
- All names must be unique: no overloading, and a local variable may not reuse the
  name of another visible variable, a constant or a type (no shadowing, `E0202`).
  Functions live in a separate namespace: `name(...)` calls the function `name`
  unless a local variable `name` holds a function value, so a variable may be
  called `count` or `max`.

### Files

`import "path.ink"` makes every top-level declaration of that file visible
(and vice versa: files imported this way share one flat namespace, so names must
be unique across them). Paths are relative to the importing file, use `/`, and
end in `.ink`. A file is loaded once no matter how often it is imported; import
cycles are fine. Only the root file may define `main`.

`import "path.ink" as name` imports the file as a module instead: its
declarations do not enter the shared namespace and are written `name.x`.

```text
import "lib/geom.ink" as geom

fn total(shapes: [geom.Shape]) -> Int {
  var sum = 0
  for s in shapes {
    match s {
      geom.Shape.Circle(r) { sum += geom.area(s) }
      _ { }
    }
  }
  return sum + geom.width(geom.origin(), geom.Point(x: 3, y: 4))
}
```

- Functions, structs, enums (`name.Enum.Variant`), constants and generic
  declarations of the module are all reached through `name.`; the importing
  program may declare the same plain names itself without a clash.
- Inside the module file nothing changes: it uses its own declarations by their
  plain names (they take precedence over declarations of the shared namespace).
- Each file chooses its own name for a module it imports (`as geom` in one
  file, `as g` in another). A file is imported either always as a module or
  always without `as`, and one name stands for one file in the whole program;
  otherwise E0207. Diagnostics and exported names use the name of the first
  import.
- Method call syntax uses plain function names: write `geom.area(s)`, not
  `s.geom.area()`.
- A declaration comes before a module of the same name: if an enum `Shape` is
  visible, `Shape.Circle` is its variant even when some file is imported
  `as Shape`.
- The rules for names hold inside a module as everywhere else: no names starting
  with `__`, no declaration named like a built-in type or built-in function
  (`Int`, `len`, ...), and a local variable may not have the name of a constant
  or type of its own module (E0202).
- Files are identified by their path as written (after resolving `.` and `..`),
  so always import a file under one spelling.

### Generics

Functions, structs and enums may take type parameters:

```ink
struct Pair<A, B> { first: A, second: B }
enum Tree<T> { Leaf, Node(Tree<T>, T, Tree<T>) }

fn map<T, U>(xs: [T], f: fn(T) -> U) -> [U] {
  let out: [U] = []
  for x in xs { push(out, f(x)) }
  return out
}
```

- Type arguments are written only in types: `Pair<Int, Str>`, `[Tree<Int>]`.
- At a call or construction they are **inferred** from the argument types and,
  if needed, from the expected type; they are never written at the call:
  `map(xs, f)`, `Pair(first: 1, second: "a")`, `let t: Tree<Int> = Tree.Leaf`.
  If they cannot be inferred the compiler reports `E0318`.
- Generic code is compiled separately for each combination of concrete types
  and is type-checked per instantiation: an operator used on a `T` must be
  valid for every type the function is actually called with. A generic
  function that is never called is still checked for everything that does not
  depend on its type arguments (names, arity, effects, missing returns).
- Patterns use the plain enum name: `Tree.Node(l, v, r)`.
- Generic functions cannot be `pub` and cannot be used as values without
  wrapping them in an anonymous function.

### Generic code that needs operations (no traits)

Ink has no traits, interfaces or overloading: a call always names exactly one
function. A generic function that needs an operation on `T` (compare, print,
hash) receives it explicitly, as a function value or as a struct of function
values. Nothing is resolved behind the scenes, and the same type can be used
with different operations.

```ink
struct Ops<T> {
  less: fn(T, T) -> Bool
  show: fn(T) -> Str
}

fn int_ops() -> Ops<Int> {
  return Ops(less: fn(a: Int, b: Int) -> Bool { return a < b }, show: fn(a: Int) -> Str { return Str(a) })
}

fn sort<T>(xs: [T], ops: Ops<T>) {
  for i in 1..len(xs) {
    let v = xs[i]
    var j = i
    while j > 0 && ops.less(v, xs[j - 1]) {
      xs[j] = xs[j - 1]
      j -= 1
    }
    xs[j] = v
  }
}

fn main() uses io {
  let ns = [5, 2, 9, 1]
  ns.sort(int_ops())
  for n in ns { print(int_ops().show(n)) }
}
```

## 5. Statements

```ink
let x = 10                 // immutable binding (type inferred)
var total: Float = 0.0     // mutable binding (optional type annotation)
let _ = compute()          // explicitly discard a value
total = total + 1.5        // assignment (only to `var` bindings)
total += 2.0               // compound: += -= *= /= %=
xs[i] = 5                  // array element assignment
p.field = 3                // struct field assignment

if cond { ... } else if other { ... } else { ... }

while cond { ... }
for i in 0..n { ... }      // i = 0, 1, ..., n-1 (end exclusive); i is immutable
for i, x in xs { ... }     // index and element of an array: i = 0, 1, ...
for k in m { ... }         // the keys of a Map (sorted) or IntMap: the same as `for k in map_keys(m)`
for k, v in m { ... }      // each key of a Map / IntMap with its value
for item in array { ... }  // each element in order
break                      // leave the innermost loop
continue                   // next iteration of the innermost loop

return value
match value { ... }
some_function(args)        // call for effect
```

- Every variable must be initialized where it is declared.
- Conditions must be `Bool` (`if n { }` is an error; write `if n != 0 { }`).
- `if`, `while`, `for` and `match` are statements, not expressions; braces are mandatory.
- **A result must be handled.** A call may stand alone and drop a plain value
  (`pop(xs)`, `map_remove(m, k)`, `try save(x)`), but a statement whose value is
  a result `T!` is an error (`E0305`): handle it with `try`, `match` or
  `unwrap`, or ignore it on purpose with `let _ = f()`. A returned error can
  never be dropped silently. An expression that is not a call and has a value
  (`a == b`, `x + 1`) is the same error, since it does nothing.

### match

`match` works on enums, optionals and results, and must be exhaustive.

```ink
match shape {
  Shape.Circle(r) { ... }          // variant patterns are always `Enum.Variant`
  Shape.Rect(w, _) { ... }         // `_` ignores a payload value
  _ { ... }                        // wildcard arm, must be last
}
match maybe { some(v) { ... }  none { ... } }
match result { ok(v) { ... }  err(message) { ... } }
```

A tuple groups 2 to 4 values without naming them: the type `(Int, Str)`, the
value `(1, "a")`, the parts `t.0`, `t.1`, and `let (n, s) = f()` takes them apart
(`_` skips a part). A tuple is the standard struct `Tuple2<A, B>` (`Tuple3`,
`Tuple4`) with fields `_0`, `_1`, ...; like other structs it is not compared with
`==`. For more parts, or parts with meaning, use a struct.

A map is written `{"a": 1, "b": 2}` (a `Map<V>`; with whole-number keys,
`{1: "one"}`, an `IntMap<V>`). The values have one type, a key written twice
keeps the later value, and `{}` is an empty map whose type comes from where it
is used (`let m: Map<Int> = {}`, `let n: IntMap<Str> = {}`). All keys are
evaluated first, in order, then all values.

Indexing a `Map<V>` or `IntMap<V>` is another spelling of the map functions:
`m[k]` is `map_get(m, k)` and so an optional `V?` (`m[k] ?? 0`), and the
statement `m[k] = v` is `map_set(m, k, v)`. Compound assignment is not
available on an entry, since it may be missing: `m[k] = (m[k] ?? 0) + 1`.

A match can give a value in three places: `let x = match v { ... }` (also with
`var` and a type annotation), `x = match v { ... }` and `return match v { ... }`.
Each arm then ends with its value; an arm may instead leave with `return`,
`break`, `continue` or a call that never returns (`panic`). The arms of a
`let` give their values one type (that of the annotation, or of the first arm
with a value), and the arms may not read the variable being defined.

```ink
let name = match shape {
  Shape.Circle(r) { "circle of " + Str(r) }
  Shape.Rect(w, h) {
    let a = w * h
    "rectangle of area " + Str(a)
  }
}
return match n { 0 { "zero" }  1 | 2 { "few" }  _ { "many" } }
```

Elsewhere (inside a larger expression) `match` is still a statement.

For a single case there is a short form: `if let PATTERN = value { ... } else { ... }`
runs the first block when the value matches (binding the names of the pattern)
and the `else` block, if any, otherwise; `while let PATTERN = value { ... }`
repeats while it matches.

```ink
if let some(n) = map_get(m, key) { print(Str(n)) } else { print("missing") }
if let ok(text) = read_file(path) { ... }
while let some(line) = file_read_line(f) { ... }
```

A `match` whose first arm is a value compares for equality instead. That first
arm must begin with a literal or a plain constant name (`0 { ... }`,
`"a" { ... }`, `LIMIT { ... }`); later arms may be any expression. The
values are expressions of a type `==` works on (literals, constants; an
optional subject may be compared with plain values), several per arm are
separated by `|`, and the last arm must be `_`:

```ink
match level {
  "debug" { return 0 }
  "warn" | "warning" { return 2 }
  _ { return -1 }                  // required, may be empty: `_ { }`
}
match n { 0 { ... }  1 | 2 | 3 { ... }  -1 { ... }  LIMIT { ... }  _ { ... } }
```

The subject is evaluated once; the arms are tried in order.

## 6. Expressions

Operators, from lowest to highest precedence (all binary operators are
left-associative except `??` and `? :`):

| Level | Operators | Operands |
|---|---|---|
| 1 | `c ? a : b` (right-assoc) | conditional: `c` is a Bool, `a` and `b` have the same type; only the chosen one is evaluated. `a < 0 ? "neg" : a == 0 ? "zero" : "pos"` |
| 2 | `\|\|` | Bool (short-circuit) |
| 3 | `&&` | Bool (short-circuit) |
| 4 | `==` `!=` `<` `<=` `>` `>=` | cannot be chained: `a < b < c` is an error |
| 5 | `\|` | Int bitwise or |
| 6 | `^` | Int bitwise xor |
| 7 | `&` | Int bitwise and |
| 8 | `<<` `>>` | Int shifts (`>>` is arithmetic) |
| 9 | `+` `-` `+%` `-%` | |
| 10 | `*` `/` `%` `*%` | |
| 11 | `??` (right-assoc) | `T? ?? T` gives `T`: the value, or the right side if `none`. On a result, `T! ?? T` gives the value or, for an error, the right side (the error text is dropped). The right side is evaluated only when needed. It binds tighter than every other binary operator: `x ?? 0 + 1` is `(x ?? 0) + 1` and `f(a) ?? -1 == 2` is `(f(a) ?? -1) == 2`; put a longer default in parentheses, `x ?? (a + b)` |
| 12 | unary `-` `!` `try` | |
| 13 | `f(x)` `a[i]` `s.field` | |

Bitwise operators bind tighter than comparisons, so `x & 1 == 0` means
`(x & 1) == 0`. Unary minus applies to the whole postfix chain: `-x.abs()` and
`-5.abs()` both mean `-(abs(...))`.

Nesting is limited to 256 levels (parentheses, blocks, types, and chains such
as `a + b + c + ...` or `x.f().g()...` each count one level per element);
deeper code is rejected with E0101, so no input can exhaust the compiler.

- `+ - * /` work on two `Int`s or two `Float`s. `+` also concatenates two `Str`s.
- `%`, bitwise operators and shifts are `Int` only.
- An optional of one of the types below is compared the same way: `T? == T?` is
  true if both are `none` or both hold equal values, `T? == T` if the optional
  holds that value, and `x == none` asks whether it is empty. The optional is
  written on the left.
- `==` and `!=` work on `Int`, `Float`, `Bool`, `Str` (by content) and enums without
  payloads. `< <= > >=` work on `Int`, `Float` and `Str` (strings in byte order, a
  prefix first: `"ab" < "abc" < "b"`; `compare(a, b)` gives the same order as a number).
- `/` and `%` on `Int` truncate toward zero (`-7 / 2 == -3`, `-7 % 2 == -1`).

Other expression forms:

```ink
Point(x: 1.0, y: 2.0)      // struct construction: all fields, by name, in declaration order
Shape.Circle(2.0)          // enum variant with payload
Color.Red                  // enum variant without payload
[1, 2, 3]                  // array literal
[0; n]                     // array of n copies of a value
let xs: [Int] = []         // empty array needs a known element type
some(x)   none             // optional values (`none` needs a known type)
ok(x)     err("message")   // result values (`err` needs a known type)
xs[i]                      // array element (bounds-checked)
s[i]                       // byte i of a Str, as an Int 0..255
try expr                   // see below
fn(x: Int) -> Int { return x + 1 }   // anonymous function, see section 7
```

### Method call syntax

`x.f(a, b)` means exactly `f(x, a, b)`: the value before the dot becomes the
first argument. It works with every function (your own, generic, built-in),
so calls can be chained left to right:

```ink
fn double(x: Int) -> Int { return x * 2 }

fn main() uses io {
  let xs = [3, 1, 2]
  xs.push(4)
  print(Str(xs.len().double()))               // same as double(len(xs))
  print("a, b ,c".split(",").join("+").trim())
}
```

There are no methods attached to types, no `self` and no overloading: `x.f(a)`
and `f(x, a)` are the same call. The value before the dot is type-checked on
its own first, so it cannot be a bare `none`, `[]` or a variant of a generic
enum whose type would only follow from the parameter (write `f(none)`). Two forms keep
their own meaning: `Enum.Variant(...)` constructs a variant, and if `x` is a
struct with a field `f`, then `x.f(a)` calls the function stored in that field.

### Error handling with `T!` and `try`

A function that can fail returns `T!`. `try e` evaluates `e` (a result); if it is
`ok(v)` the value is `v`; if it is `err(m)` the enclosing function immediately
returns `err(m)`. `try` is allowed in functions whose return type is a result,
and in `main`, where an error ends the program: `error: m` is written to
standard error and the exit status is 1.

```ink
fn parse_pair(a: Str, b: Str) -> Int! {
  let x = try to_int(a)          // returns early with the error, if any
  let y = try to_int(b)
  return ok(x + y)
}
```

`unwrap(x)` extracts the value of a `T?` or `T!` and traps if there is none.

`panic(...)` never produces a value, so it cannot be used where a value is
needed (`let x = panic("...")` is error `E0314`) — with two exceptions that
read naturally: `return panic("...")` and `value ?? panic("...")`.

## 7. Function values

Functions are values of type `fn(ParamTypes) -> Result`.

```ink
fn double(x: Int) -> Int { return x * 2 }

fn apply(f: fn(Int) -> Int, x: Int) -> Int { return f(x) }

fn adder(n: Int) -> fn(Int) -> Int {
  return fn(x: Int) -> Int { return x + n }      // anonymous function capturing n
}

fn main() uses io {
  print(Str(apply(double, 21)))                  // a named function as a value
  let add5 = adder(5)
  print(Str(add5(1)) + " " + Str(adder(1)(1)))
  let fs = [double, add5, fn(x: Int) -> Int { return -x }]
  print(Str(fs[2](7)))
}
```

- An anonymous function is written like a declaration without a name. Parameter
  and return types are always explicit.
- **Capture is by value and read-only.** An anonymous function may use the
  immutable (`let`, parameter, loop) variables of the enclosing function; it
  receives a copy made when the function value is created. Using a `var` of the
  enclosing function is an error (`E0317`): copy it into a `let` first.
  (Captured arrays and structs are references, as everywhere.)
- Effects are part of the type: `fn(Str) uses io`. Calling a function value
  requires its effects, exactly like calling a named function. A function with
  fewer effects may be passed where one with more is expected.
- In a type, `uses` belongs to the innermost function type it follows:
  `fn() -> fn() uses io` is a pure function returning a function that uses io.
  To give the effect to the outer function instead, parenthesize the inner
  type: `fn() -> (fn()) uses io`.
- Function values cannot be compared. Built-in functions (`len`, `push`, ...)
  and generic functions must be wrapped in an anonymous function to be passed.

## 8. Integer safety

`Int` arithmetic never silently wraps:

| Situation | Behaviour |
|---|---|
| `+ - *` or unary `-` overflow | trap: `integer overflow` |
| `/` or `%` by zero | trap: `division by zero` |
| `MIN / -1` | trap: `integer overflow` |
| shift count outside 0..63 | trap |
| wrapping wanted (hashes, checksums) | use `+%` `-%` `*%`, which wrap modulo 2^64 |

The compiler removes checks it can prove unnecessary (for example on loop
counters) and hoists loop-invariant checks, so checked arithmetic is cheap.

## 9. Effects (capabilities)

A function may only perform an effect that it declares after its return type:

```ink
fn pure_math(x: Int) -> Int { return x * 2 }             // no effects: cannot do I/O
fn greet(name: Str) uses io { print("hi " + name) }
fn timed() -> Int uses io, time { print("t"); return clock_ns() }
```

| Effect | Grants |
|---|---|
| `io` | standard streams: `print`, `write`, `eprint`, `read_line`, `read_bytes` |
| `fs` | files below the current directory (relative paths only): `read_file`, `write_file`, `append_file`, `file_exists`, `file_size`, `remove_file`, `rename_file`, `list_dir`, `walk_dir`, `dir_exists`, `make_dir`, `remove_dir`, `remove_tree`, and files read or written in pieces: `file_open`, `file_read_line`, `file_read`, `file_write`, `file_flush`, `file_sync`, `file_seek`, `file_close`, `file_with` |
| `time` | `clock_ns`, `unix_ms`, `sleep_ms` |
| `env` | `args`, `exit`, `env_get`, `memory_bytes`, `memory_peak_bytes` |
| `rand` | `random_int` |
| `net` | TCP connections: `net_connect`, `net_send`, `net_recv`, `net_close`, listening: `net_listen`, `net_accept`, `net_listener_port`, `net_close_listener`, and `net_wait` (native programs only) |
| `proc` | other programs: `proc_run`, `proc_exec`, and in the background `proc_start`, `proc_wait`, `proc_running`, `proc_stop` (native programs only) |
| `dev` | hardware devices: `dev_open`, `dev_serial`, `dev_read`, `dev_write`, `dev_close` (native programs only) |
| `ffi` | C functions of shared libraries: `ffi_open`, `ffi_call`, `ffi_alloc`, `ffi_free`, `ffi_read`, `ffi_write`, `ffi_put`, `ffi_get`, `ffi_with` (native 64-bit programs only; **not memory safe**) |

Calling a function that uses an effect requires the caller to declare it too
(error `E0400`, with the exact signature change in the hint). A function without
`uses` is therefore guaranteed to be free of I/O, including everything it calls
and every function value it invokes. Traps (`panic`, overflow, ...) are not effects.

The entry points are the exception: `main`, and a `test_...` function without
parameters, need no `uses`; they get the effects of what they call (writing
them is allowed). Every other function declares its effects, so a signature
without `uses` still says that the function touches nothing outside. A test
function that other code calls or passes as a value should declare its
effects like any function: the compiler asks for them when the use comes
before the definition, and a caller always sees the complete list.

The compiled WebAssembly or JavaScript module asks its host only for the
capabilities the program can reach (they are listed in the module: see section
15), and a host can refuse to start a module whose capabilities it does not
grant. File access is confined to one directory chosen by the host; paths that
leave it fail with an error result.
In native programs the same rule holds for the current directory: relative paths
without `..`, no device names, no link that leads outside, and no file with more
than one hard link.

### Network (`net`)

Native programs (C back end) can open TCP connections and listen for them. Building a
program that uses `net` for another target is an error (E0402): WebAssembly
hosts and browsers offer no sockets.

```text
fn fetch_banner(host: Str, port: Int) -> Str! uses net {
  let c = try net_connect(host, port, 3000)        // wait at most 3 s
  let _ = try net_send(c, "HELLO\r\n", 3000)
  let line = try net_recv(c, 512, 3000)            // "" means the other side closed
  net_close(c)
  return ok(line)
}
```

- Declaring `uses net` is not enough to connect anywhere: the person who runs
  the program lists the permitted destinations in the environment variable
  `INK_ALLOW_NET` (`host:port,host:port`, matched exactly; an empty value
  permits nothing). Without the variable every connection is permitted.
  A connection outside the list fails with an error result.
- A host name that resolves to a loopback, private or link-local address is
  refused, so a public name cannot be redirected into the local network; use
  `localhost` or the IP address for local services.
- Every operation has a time limit (also for a whole `net_send`; no single wait
  exceeds 10 minutes), data is plain bytes (`Str`), there is no TLS, and at most
  250 connections (outgoing and accepted together) and 8 listeners are open at a time. A closed
  connection stays closed: its value never refers to a later connection.
- `NetConn` and `NetListener` values come only from the functions above; they
  cannot be constructed or inspected by user code (E0206 / E0204).
- Listening works the same way: `net_listen(addr, port)` only succeeds for an IP
  address and port listed in `INK_ALLOW_LISTEN` if that variable is set, and on any without it (`127.0.0.1:8080`; `addr:0` permits
  a port chosen by the system, see `net_listener_port`). Names are not resolved.
  An IPv6 address serves IPv6 only: listing `:::8080` does not open IPv4.
- Both allow lists are written without spaces or brackets: `host:port` entries
  separated by commas, the port after the last colon (`::1:8080`).
  `net_accept(l, timeout_ms)` waits for the next client.
- To serve several clients at once, either give each one a thread (see
  "Threads and channels"; connection ids work in every thread) or let `net_wait(conns,
  listeners, timeout_ms)` waits until any of them is ready and returns the ready
  indexes (`i` for `conns[i]`, `len(conns) + j` for `listeners[j]`, an empty list
  when the time ran out); then `net_recv` or `net_accept` on those does not wait.
  A ready connection may also report an error (the client reset it): close that
  connection and carry on, rather than passing the error up with `try`, so that one
  client cannot stop the server.

```text
fn serve_one(l: NetListener) -> Bool! uses net {
  let c = try net_accept(l, 60000)
  let request = try net_recv(c, 4096, 5000)
  let _ = try net_send(c, "you sent " + Str(len(request)) + " bytes\n", 5000)
  net_close(c)
  return ok(true)
}
```
- `ink run`, `ink test` and `ink build --exe` link what a network program
  needs. If you compile a generated C file yourself on Windows, add
  `-lws2_32`.
- A server for several clients must never wait for one of them. `net_send`
  waits (up to its time limit) while the other side does not read; use
  `net_send_some`, keep what was not sent in the client's state, and send the
  rest after a later `net_wait`. `net_wait` reports what can be read or
  accepted, also a connection that the other side closed (`net_recv` then
  returns `""`); with nothing to watch it simply waits for the time given.
  Time limits are at least 1 ms.
- At most 250 connections and 8 listeners are open at a time (so `net_wait`
  takes at most 258); `net_connect` and `net_accept` return the error
  `too many open connections` beyond that.
- Errors are texts that start with the function name, followed by one of:
  `connection not allowed (...)`, `cannot resolve the host name`,
  `connection failed`, `timed out`, `the connection is closed`,
  `too many open connections`, `invalid argument`,
  `cannot listen on that address (in use or not available)`. Test for a case
  with `contains(e, "timed out")`.

### Other programs

A native program with the `proc` effect can run other programs and so use any
tool installed on the machine (compilers, version control, device utilities).

```ink
fn main() uses io, proc {
  match proc_run("git", ["status", "--short"], "", 10000) {
    ok(r) {
      // r.status: exit status (0 usually means success); r.out, r.err: what it printed
      if r.status == 0 { print(r.out) } else { eprint(r.err) }
    }
    err(e) { eprint(e) }        // not allowed, not found, or timed out
  }
}
```

- **Every program may be run unless the person running the Ink program
  restricts it** with the environment variable `INK_ALLOW_PROC`: a comma
  separated list, each entry exactly as the Ink program names it
  (`INK_ALLOW_PROC=git,cc`; `*` allows every program, an empty value none).
  Running a program outside the list is an error value.
- There is no shell: each element of `args` reaches the program unchanged, so
  spaces, quotes, `&`, `|`, `$` and `%` in arguments are safe. To use shell
  features, run the shell itself as the program (`sh` with `["-c", "..."]`).
- The program is found the way the system finds commands (`PATH`). On Windows
  the system looks in the directory of the running program, the current
  directory and the Windows system directories before `PATH`, so a name such
  as `sort` or `find` is the Windows tool even if another one comes first in
  `PATH`: give the full path, or run it through a shell (`sh` with
  `["-c", "sort"]`). Batch files (`.bat`, `.cmd`) cannot be run directly.
- Every run has a time limit (`timeout_ms`, at most one hour). When it expires
  the program is stopped and the result is an error.
- `proc_run` gives the program `input` as its standard input and collects its
  output. `proc_exec` lets it share this program's standard input and output
  (what it prints appears directly) and returns only the exit status.
- `proc_start` starts a program and returns at once; the program runs beside
  this one. Besides threads (see "Threads and channels"), this is how one Ink
  program does two things at a time in separate processes: start the same executable again in another role
  (`proc_start(args()[0], ["server"], "")`), a server in one process and its
  clients in another. `proc_wait(p, timeout_ms)` collects its status and
  output (and stops it if it has not ended in time), `proc_running(p)` asks,
  `proc_stop(p)` ends it. A started program that is neither collected nor
  stopped keeps running after this program ends.
- `ProcResult` values come only from `proc_run` and `proc_wait`.
- The error value is a text that starts with the function name and the program,
  followed by one of: `not allowed (...)`, `cannot start the program (...)`,
  `timed out (the program was stopped)`, `invalid argument`. Test for the case
  with `find(e, "timed out", 0) >= 0`. After a timeout the output written so
  far is not available.
- In WebAssembly and JavaScript programs the code compiles, and both functions
  always return an error.

### Devices

A native program with the `dev` effect can exchange bytes with hardware: serial
ports (microcontrollers, instruments, modems) and the device files of the
system (on Linux for example `/dev/i2c-1`, `/dev/hidraw0` or the files under
`/sys/class/gpio` and `/sys/class/leds`).

```ink
fn read_sensor() -> Str! uses dev {
  let port = try dev_open("/dev/ttyUSB0")          // on Windows: "COM3"
  let _ = try dev_serial(port, 115200)             // 8 data bits, no parity, 1 stop bit
  let _ = try dev_write(port, "MEASURE\n", 1000)
  let line = try dev_read(port, 100, 2000)         // "" if nothing arrived in 2 seconds
  dev_close(port)
  return ok(line)
}
```

- **Every device may be opened unless the person running the program
  restricts it** with the environment variable `INK_ALLOW_DEV`: comma
  separated device names, each exactly as the Ink program names it (`*` allows
  every device, an empty value none).
- `dev_read` returns as soon as some bytes are there, at most `max`; an empty
  string means nothing arrived within `timeout_ms`. A device that has ended
  (not a serial port) gives the error "end of input".
- `dev_serial` is only for serial ports; other devices need no setup.
- On Windows the time limit of `dev_read` applies to serial ports and pipes.
- In WebAssembly and JavaScript programs the code compiles, and every function
  returns an error.

### Foreign functions

A native program with the `ffi` effect can load a shared library and call its C
functions. This reaches everything the system offers that Ink has no function
for: device control calls (`ioctl`, `DeviceIoControl`), USB and Bluetooth
libraries, windows and graphics, any C library.

```ink
fn terminal_columns() -> Int! uses ffi {             // Linux: ioctl(1, TIOCGWINSZ, &winsize)
  let libc = try ffi_open("libc.so.6")
  let size = try ffi_alloc(8)                        // struct winsize: 4 unsigned shorts
  let r = try ffi_call(libc, "ioctl", [1, 0x5413, size])
  let bytes = ffi_read(size, 8)
  ffi_free(size)
  if ffi_int32(r) != 0 { return err("not a terminal") }
  return ok(bytes[2] + bytes[3] * 256)
}
```

```ink
fn memory_mb() -> Int! uses ffi {                    // Windows: GlobalMemoryStatusEx(&status)
  let kernel = try ffi_open("kernel32.dll")
  // ffi_with lends 64 bytes (struct MEMORYSTATUSEX) and frees them afterwards, whatever happens
  return ffi_with(64, fn(status: Int) -> Int! uses ffi {
    ffi_put(status, 4, 64)                           // DWORD dwLength = 64
    let done = try ffi_call(kernel, "GlobalMemoryStatusEx", [status])
    if ffi_uint32(done) == 0 { return err("GlobalMemoryStatusEx failed") }
    return ok(ffi_get(status + 8, 8) / 1048576)      // DWORDLONG ullTotalPhys
  })
}
```

```ink
fn computer_name() -> Str! uses ffi {                // Windows: GetComputerNameA(buffer, &size)
  let kernel = try ffi_open("kernel32.dll")
  return ffi_with(264, fn(mem: Int) -> Str! uses ffi {
    ffi_put(mem, 4, 256)                             // the out-parameter: DWORD size at mem, in and out
    let done = try ffi_call(kernel, "GetComputerNameA", [mem + 8, mem])   // buffer at mem + 8
    if ffi_int32(done) == 0 { return err("GetComputerNameA failed") }
    return ok(ffi_read(mem + 8, ffi_get(mem, 4)))    // the function stored the length at mem
  })
}
```

- **Every library may be loaded unless the person running the program
  restricts it** with the environment variable `INK_ALLOW_FFI`: comma
  separated library names, each exactly as the Ink program names it (`*` allows
  every library, an empty value none).
- `ffi_call(lib, "name", args)` passes up to 8 arguments, each an `Int`: a
  number or an address. The result is the raw 64 bits the function returned;
  the upper 32 bits are undefined when the C function returns a 32-bit type, so
  use `ffi_int32(v)` for `int` / `BOOL` and `ffi_uint32(v)` for `unsigned` /
  `DWORD`. Floating-point
  arguments and results, structs passed by value and callbacks are not supported.
- `ffi_open` of a library that is already loaded returns the same library, so
  it may be called wherever the library is needed. For a C function that
  returns nothing (`void`), ignore the result: `let _ = try ffi_call(...)`.
- With `ffi_alloc` and `ffi_free` used directly, a `try` between them that
  leaves the function leaks the memory. `ffi_with(size, body)` avoids that: it
  calls `body` with the address and frees the memory when `body` returns,
  with a value or with an error.
- Memory for C comes from `ffi_alloc(size)` (zeroed, not garbage collected,
  released with `ffi_free`). `ffi_write(addr, data)` and `ffi_read(addr, n)`
  copy bytes to and from any address: exactly the bytes of the `Str`, zero
  bytes included and none added, so a C string is written as
  `ffi_write(addr, text + "\0")` into at least `len(text) + 1` bytes. An
  out-parameter (`int *`, `DWORD *`) is the address of memory from
  `ffi_alloc` / `ffi_with`, set with `ffi_put` and read with `ffi_get`. `ffi_put(addr, size, value)` and
  `ffi_get(addr, size)` store and load one little-endian integer of 1, 2, 4 or
  8 bytes (the byte order of x86-64 and ARM64); `ffi_get` gives sizes 1, 2 and
  4 as non-negative numbers and size 8 as the 64-bit value.
- **This is outside Ink's safety guarantees.** A wrong address, length or
  argument list can crash the program or corrupt its memory, exactly as in C.
  Keep `ffi` code in small functions with a safe signature (as above).
- Functions that take a variable number of arguments (`printf`, and on Apple
  ARM64 also `ioctl`, `open`, `fcntl`) follow a different calling convention
  on some systems and may not work.
- In WebAssembly and JavaScript programs the code compiles; `ffi_open`,
  `ffi_call` and `ffi_alloc` always return an error.

## 10. Built-in functions

| Function | Description |
|---|---|
| `len(x: Str \| [T]) -> Int` | number of bytes / elements |
| `push(a: [T], v: T)` | append to an array |
| `pop(a: [T]) -> T` | remove and return the last element; traps if empty |
| `unwrap(x: T? \| T!) -> T` | the contained value; traps on `none` / `err` |
| `panic(message: Str)` | stop the program with a message (never returns) |
| `assert(cond: Bool, message: Str)` | `panic(message)` if `cond` is false; `assert(cond)` is the same with the message `"assertion failed"` |
| `sqrt(x)`, `floor(x)`, `ceil(x)` | `Float -> Float` |
| `abs(x)`, `min(a, b)`, `max(a, b)` | `Int` |
| `fabs(x)`, `fmin(a, b)`, `fmax(a, b)` | the same for `Float` (`fmin`/`fmax` ignore a NaN argument) |
| `trunc(x)`, `round(x)` | `Float -> Float`: toward zero / to nearest, halves away from zero |
| `sin(x)`, `cos(x)`, `tan(x)` | trigonometry, angles in radians (any magnitude) |
| `asin(x)`, `acos(x)`, `atan(x)`, `atan2(y, x)` | inverse trigonometry; `atan2` gives the angle of the point (x, y) in -pi..pi |
| `exp(x)`, `ln(x)`, `log2(x)`, `log10(x)` | e^x and logarithms (`ln(0.0)` is `-inf`, of a negative number NaN) |
| `pow(x, y)` | x to the power y (NaN for a negative x with a non-integer y) |
| `substr(s: Str, start: Int, end: Int) -> Str` | bytes `start..end` (end exclusive); panics if out of range |
| `find(s: Str, needle: Str, start: Int) -> Int` | byte index of the first match at or after `start`, or `-1` |
| `split(s: Str, sep: Str) -> [Str]` | pieces of `s` between occurrences of `sep` |
| `join(parts: [Str], sep: Str) -> Str` | concatenate with a separator (linear time) |
| `trim(s: Str) -> Str` | without leading/trailing spaces, tabs, newlines |
| `starts_with(s, prefix)`, `ends_with(s, suffix)` | `Bool` |
| `compare(a: Str, b: Str) -> Int` | byte-wise order: negative, `0` or positive |
| `bytes(s: Str) -> [Int]` | bytes of a string |
| `from_bytes(a: [Int]) -> Str` | string from bytes (each 0..255, else panic) |
| `parse_int(s: Str) -> Int?` | decimal integer with optional leading `-` |
| `parse_float(s: Str) -> Float?` | `[-]digits[.digits][e[+-]digits]` (a digit on at least one side of the point), or `inf`, `-inf`, `nan`; correctly rounded |
| `fmt_float(x: Float, decimals: Int) -> Str` | `x` with exactly `decimals` (0..100) digits after the point, rounded from its exact value, halves away from zero: `fmt_float(3.14159, 2)` is `"3.14"` |
| `to_lower(s: Str) -> Str`, `to_upper(s: Str) -> Str` | ASCII letters converted, other bytes unchanged |
| `chr(c: Int) -> Str` | the one-byte string for a byte value 0..255 (panics outside) |
| `repeat_str(s: Str, n: Int) -> Str` | `s` repeated `n` times |
| `pad_left(s: Str, width: Int, fill: Int) -> Str` | `s` with `fill` bytes added on the left up to `width` bytes: `pad_left("7", 3, '0')` is `"007"` |
| `pad_right(s: Str, width: Int, fill: Int) -> Str` | the same on the right |
| `contains(s: Str, needle: Str) -> Bool` | whether `needle` occurs in `s` |
| `trim_left(s: Str) -> Str`, `trim_right(s: Str) -> Str` | without leading / trailing spaces, tabs, newlines |
| `char_count(s: Str) -> Int` | number of characters (code points) of UTF-8 text; `len(s)` counts bytes |
| `replace(s: Str, from: Str, to: Str) -> Str` | every occurrence of `from` replaced by `to` |
| `to_hex(n: Int) -> Str` | hexadecimal digits, lower case, no prefix |
| `sum_ints(xs: [Int]) -> Int`, `sum_floats(xs: [Float]) -> Float` | the sum of the elements (0 for an empty array) |
| `find_int(xs: [Int], v: Int) -> Int`, `find_str(xs: [Str], v: Str) -> Int` | index of the first element equal to `v`, or -1 |
| `max_ints(xs) -> Int?`, `min_ints(xs) -> Int?`, `max_floats(xs) -> Float?`, `min_floats(xs) -> Float?` | the largest / smallest element; `none` for an empty array |
| `sort_floats(xs: [Float])` | sort in place, smallest first |
| `sorted_by(xs: [T], less: fn(T, T) -> Bool) -> [T]` | a sorted copy; `xs` is not changed (`sort_by` sorts in place) |
| `Date(year, month, day)`, `parse_date(s: Str) -> Date?`, `format_date(d) -> Str` | a calendar date; `"YYYY-MM-DD"` to a date (`none` if it is not one or does not exist) and back |
| `date_days(d: Date) -> Int`, `date_from_days(n: Int) -> Date`, `date_add_days(d, n) -> Date` | days from 1970-01-01 to the date and back (the difference of two is the days between); the date `n` days later |
| `date_weekday(d: Date) -> Int`, `date_valid(d: Date) -> Bool` | 0 = Monday ... 6 = Sunday; whether the date exists |
| `insert_at(xs: [T], i: Int, v: T)` | put `v` into `xs` at index `i` (the later elements move up); panics if out of range |
| `rng_new(seed: Int) -> Rng`, `rng_next(r) -> Int`, `rng_below(r, n) -> Int`, `rng_float(r) -> Float`, `rng_shuffle(r, xs)` | a seeded random number generator (no effect): the same seed gives the same numbers on every back end; 64 bits, `0..n-1`, `0.0..1.0`, a shuffle in place. Not for secrets |
| `remove_at(xs: [T], i: Int) -> T` | take the element at index `i` out of `xs` and return it; panics if out of range |
| `find_last(s: Str, needle: Str) -> Int` | index of the last occurrence, or -1 |
| `lines(s: Str) -> [Str]` | the lines of `s` without `\n` / `\r\n`; a last line end does not add an empty line (`split(s, "\n")` does) |
| `words(s: Str) -> [Str]` | the parts of `s` between runs of spaces, tabs and line ends (no empty parts) |
| `make_dir(path: Str) -> Bool! uses fs` | make a directory; its parent must exist; an error if it exists already (native only) |
| `remove_dir(path: Str) -> Bool! uses fs` | remove an empty directory (native only) |
| `walk_dir(path: Str) -> [Str]! uses fs` | every file below a directory, as paths starting with `path` (native only) |
| `format(template: Str, values: [Str]) -> Str` | the values in the places `{}` of the template, in order; `{:>8}` / `{:<8}` pad to a width at the left / right; `{{` `}}` for braces; panics if the numbers differ |
| `path_join(a: Str, b: Str) -> Str` | the two parts with one `/` between them |
| `remove_tree(path: Str) -> Bool! uses fs` | remove a directory with everything in it (native only) |
| `dir_exists(path: Str) -> Bool uses fs` | whether `path` is a directory that can be listed; `file_exists` is false for a directory (native only) |
| `process_id() -> Int? uses env` | the operating system's number for this process; `none` on WebAssembly and JavaScript |
| `file_size(path: Str) -> Int! uses fs` | size of a file in bytes, without reading it (native only) |
| `rename_file(from: Str, to: Str) -> Bool! uses fs` | give a file a new name, replacing a file that is there, in one step (native only) |
| `reverse(xs: [T]) -> [T]` | a new array with the elements in the opposite order |
| `is_digit(c: Int)`, `is_alpha(c)`, `is_alnum(c)`, `is_upper(c)`, `is_lower(c)`, `is_space(c) -> Bool` | ASCII class of a byte (`s[i]`, `'a'`) |
| `concat(a: [T], b: [T]) -> [T]` | a new array: the elements of `a`, then those of `b` |
| `slice(xs: [T], start: Int, end: Int) -> [T]` | elements `start..end` (end exclusive) as a new array; panics if out of range |
| `sort_ints(xs: [Int])`, `sort_strs(xs: [Str])` | sort in place, ascending (strings byte-wise) |
| `expect_int(got, want, what: Str)`, `expect_str(got, want, what)`, `expect_bool(got, want, what)`, `expect_float(got, want, tolerance, what)` | for tests: panic with `what: expected W, got G` if the values differ |
| `is_some(x: T?) -> Bool`, `is_none(x: T?) -> Bool` | whether an optional holds a value |
| `unwrap_or(x: T!, fallback: T) -> T` | the value of a result, or `fallback` if it is an error |
| `is_ok(x: T!) -> Bool`, `is_err(x: T!) -> Bool` | whether a result holds a value or an error (use `match` to read the error text) |
| `swap(xs: [T], i: Int, j: Int)` | exchange two elements |
| `sort_by(xs: [T], less: fn(T, T) -> Bool)` | sort in place by your own order; stable, n log n in every case |
| `map(xs: [T], f: fn(T) -> U) -> [U]` | a new array with `f` applied to every element |
| `filter(xs: [T], keep: fn(T) -> Bool) -> [T]` | a new array with the elements for which `keep` is true |
| `fold(xs: [T], start: A, f: fn(A, T) -> A) -> A` | combine the elements from left to right, starting with `start` |
| `print(s: Str) uses io` | write `s` and a newline to standard output |
| `write(s: Str) uses io` | write `s` without a newline |
| `eprint(s: Str) uses io` | write `s` and a newline to standard error |
| `read_line() -> Str? uses io` | next line of standard input, `none` at end |
| `read_bytes(n: Int) -> Str uses io` | the next n bytes of standard input (fewer only at end of input) |
| `net_connect(host: Str, port: Int, timeout_ms: Int) -> NetConn! uses net` | open a TCP connection (see section 9, Network) |
| `net_send(c: NetConn, data: Str, timeout_ms: Int) -> Int! uses net` | send all bytes within `timeout_ms` in total; the number of bytes sent |
| `net_send_some(c: NetConn, data: Str) -> Int! uses net` | send what the connection takes right now, without waiting; the number of bytes (0 if none) |
| `net_peer(c: NetConn) -> Str! uses net` | address of the other side, `"127.0.0.1:50123"` |
| `net_recv(c: NetConn, max: Int, timeout_ms: Int) -> Str! uses net` | up to `max` bytes (at most 32768); `""` when the other side closed |
| `net_lines(c: NetConn) -> NetLines`, `net_read_line(r: NetLines, timeout_ms: Int) -> Str?! uses net` | read a connection line by line: the next line without its line end, `none` when the other side has closed, an error after the time limit |
| `net_close(c: NetConn) uses net` | close the connection |
| `net_listen(addr: Str, port: Int) -> NetListener! uses net` | listen on an allowed IP address and port |
| `net_accept(l: NetListener, timeout_ms: Int) -> NetConn! uses net` | the next incoming connection |
| `net_listener_port(l: NetListener) -> Int! uses net` | the port in use (after listening on port 0) |
| `net_close_listener(l: NetListener) uses net` | stop listening |
| `net_wait(conns: [NetConn], listeners: [NetListener], timeout_ms: Int) -> [Int]! uses net` | indexes of the connections and listeners that are ready (at most 258 in total: 250 connections and 8 listeners) |
| `read_file(path: Str) -> Str! uses fs` | whole file contents |
| `write_file(path: Str, data: Str) -> Bool! uses fs` | create or replace a file |
| `file_exists(path: Str) -> Bool uses fs` | whether the file exists and can be read (to tell a missing file from a failed `read_file`) |
| `append_file(path: Str, data: Str) -> Bool! uses fs` | add `data` at the end of a file, creating it if needed |
| `list_dir(path: Str) -> [Str]! uses fs` | the names in a directory, sorted; a directory's name ends in `/` (native programs only) |
| `remove_file(path: Str) -> Bool! uses fs` | remove a file (native programs only) |
| `file_open(path: Str, mode: Str) -> File! uses fs` | open a file to read (`"r"`), create or replace (`"w"`), create only if it does not exist (`"x"`: an error otherwise, in one step, so it serves as a lock) or add at its end (`"a"`, native only); at most 60 open at a time |
| `file_with(path: Str, mode: Str, body: fn(File) -> T! uses fs) -> T! uses fs` | open the file, call `body` with it and close it when `body` is done, with a value or with an error |
| `file_flush(f: File) -> Bool! uses fs` | hand what `file_write` buffered to the system (other programs and `read_file` see it) |
| `file_sync(f: File) -> Bool! uses fs` | like `file_flush`, and wait until it is on the disk (survives a power failure; slow) |
| `file_seek(f: File, pos: Int) -> Bool! uses fs` | move a file opened with `"r"` to byte `pos`; the next read starts there (native only) |
| `file_read_line(f: File) -> Str? uses fs` | the next line without its line end; `none` at the end |
| `file_read(f: File, max: Int) -> Str uses fs` | the next up to `max` bytes; `""` at the end |
| `file_write(f: File, data: Str) -> Bool! uses fs` | write to a file opened with `"w"` or `"a"` |
| `file_close(f: File) uses fs` | close the file |
| `clock_ns() -> Int uses time` | nanoseconds of a clock that only moves forward, from an arbitrary start: for measuring durations |
| `unix_ms() -> Int uses time` | the wall clock: milliseconds since 1970-01-01 00:00 UTC |
| `sleep_ms(ms: Int) uses time` | wait `ms` milliseconds (hosts that cannot sleep wait on the clock) |
| `format_utc(ms: Int) -> Str` | a `unix_ms` value as `"2026-12-02T04:06:32.441Z"` |
| `args() -> [Str] uses env` | command-line arguments (index 0 is the program) |
| `env_get(name: Str) -> Str? uses env` | value of an environment variable, `none` if not set (always `none` in WebAssembly and JavaScript programs) |
| `memory_bytes() -> Int? uses env`, `memory_peak_bytes() -> Int? uses env` | bytes the program's values take now / at most so far (`none` in WebAssembly and JavaScript programs) |
| `proc_run(program: Str, args: [Str], input: Str, timeout_ms: Int) -> ProcResult! uses proc` | run a program and wait; the result has `status: Int`, `out: Str`, `err: Str` (see section 9, Other programs) |
| `proc_start(program: Str, args: [Str], input: Str) -> Proc! uses proc` | start a program and return at once while it runs (a server to connect to, commands side by side); at most 16 at a time |
| `proc_wait(p: Proc, timeout_ms: Int) -> ProcResult! uses proc` | wait for a started program and give its status and output; if it has not ended in time it is stopped and the result is an error (`timed out`) |
| `proc_wait_any(ps: [Proc], timeout_ms: Int) -> Int uses proc` | index of a started program that has ended (not yet collected: call `proc_wait` on it), or -1 after the time limit |
| `proc_running(p: Proc) -> Bool uses proc` | whether a started program still runs |
| `proc_stop(p: Proc) uses proc` | stop a started program (if it runs) and drop its output |
| `proc_exec(program: Str, args: [Str], timeout_ms: Int) -> Int! uses proc` | run a program that shares this program's input and output; its exit status |
| `dev_open(name: Str) -> Device! uses dev` | open a serial port or device file (see section 9, Devices) |
| `dev_serial(d: Device, baud: Int) -> Bool! uses dev` | serial settings: this speed, 8 data bits, no parity, 1 stop bit |
| `dev_read(d: Device, max: Int, timeout_ms: Int) -> Str! uses dev` | up to `max` bytes; `""` if nothing arrived in time; the error "end of input" when a device that is not a serial port has ended |
| `dev_write(d: Device, data: Str, timeout_ms: Int) -> Int! uses dev` | write all bytes; the number written |
| `dev_close(d: Device) uses dev` | close the device |
| `ffi_open(name: Str) -> Library! uses ffi` | load a shared library (see section 9, Foreign functions) |
| `ffi_call(lib: Library, function: Str, args: [Int]) -> Int! uses ffi` | call a C function with up to 8 integer or address arguments; its raw 64-bit result |
| `ffi_int32(v: Int) -> Int` | the low 32 bits as a signed number (result of a C `int` function) |
| `ffi_alloc(size: Int) -> Int! uses ffi` | address of `size` zeroed bytes outside the garbage collector |
| `ffi_free(addr: Int) uses ffi` | release memory from `ffi_alloc` |
| `ffi_with(size: Int, body: fn(Int) -> T! uses ffi) -> T! uses ffi` | call `body` with the address of `size` zeroed bytes and free them afterwards |
| `ffi_write(addr: Int, data: Str) uses ffi` | copy exactly the bytes of `data` to an address (add `"\0"` yourself for a C string) |
| `ffi_read(addr: Int, n: Int) -> Str uses ffi` | the `n` bytes at an address |
| `ffi_put(addr: Int, size: Int, value: Int) uses ffi` | store a little-endian integer of `size` 1, 2, 4 or 8 bytes |
| `ffi_get(addr: Int, size: Int) -> Int uses ffi` | load a little-endian integer of `size` 1, 2, 4 (non-negative) or 8 bytes |
| `ffi_uint32(v: Int) -> Int` | the low 32 bits as a non-negative number (result of a C `unsigned` / `DWORD` function) |
| `exit(code: Int) uses env` | end the program immediately with this exit status (never returns) |
| `random_int() -> Int uses rand` | 64 random bits from the host's secure source |

The Float math functions (`sin` … `pow`) are written in Ink itself, so a program
prints the same digits on every back end and every machine. Their error is below
one unit in the last place.

`Map<V>` — a map with `Str` keys (a hash table whose buckets are balanced
trees: an operation usually touches one or two entries, and stays O(log n)
even for adversarial keys; no random seed, so nothing depends on the run;
`map_keys` returns the keys in sorted order). `V` may not
be an optional type. A `Map` is opaque: it is created with `map_new()` and used
only through the functions below (its fields are private).

| Function | Description |
|---|---|
| `map_new() -> Map<V>` | empty map; `V` comes from the context: `let m: Map<Int> = map_new()` |
| `map_set(m, key, value)` | insert or replace |
| `map_get(m, key) -> V?` | value or `none` |
| `map_has(m, key) -> Bool` | membership |
| `map_remove(m, key) -> Bool` | remove; `true` if it was present |
| `map_len(m) -> Int` | number of entries |
| `map_keys(m) -> [Str]` | keys in sorted order |

`Json` — a JSON value:

```ink
enum Json { Null, Bool(Bool), Int(Int), Num(Float), Str(Str), Arr([Json]), Obj([JsonField]) }
struct JsonField { key: Str, value: Json }
```

A number without fraction or exponent that fits an `Int` is `Json.Int`
(exact), any other number `Json.Num`. An object keeps its fields in the order
of the text. Values are built and taken apart like any enum
(`Json.Arr([Json.Int(1), Json.Str("a")])`, `match v { Json.Str(s) { ... } _ { } }`).

| Function | Description |
|---|---|
| `json_parse(text: Str) -> Json!` | parse JSON text; the error names the problem and the byte |
| `json_text(v: Json) -> Str` | JSON text on one line (NaN and infinity become `null`) |
| `json_pretty(v: Json) -> Str` | JSON text over several lines, two spaces per level |
| `json_field(v: Json, key: Str) -> Json?` | field of an object; `none` if missing or not an object |
| `json_items(v: Json) -> [Json]` | elements of an array; empty for anything else |
| `json_string(v) -> Str?`, `json_int(v) -> Int?`, `json_number(v) -> Float?`, `json_bool(v) -> Bool?` | the value if it has that type (`json_number` also converts an `Int`) |

`IntMap<V>` — the same with `Int` keys (a hash table; unlike `Map` it is not
hardened against keys crafted to collide, so do not key it by numbers an
adversary chooses). `V` may not be an optional type.

| Function | Description |
|---|---|
| `imap_new() -> IntMap<V>` | empty map: `let m: IntMap<Str> = imap_new()` |
| `imap_set(m, key: Int, value)` | insert or replace |
| `imap_get(m, key) -> V?` | value or `none` |
| `imap_has(m, key) -> Bool` | membership |
| `imap_remove(m, key) -> Bool` | remove; whether it was present |
| `imap_len(m) -> Int` | number of entries |
| `imap_keys(m) -> [Int]` | all keys, ascending |

The error texts of the file functions start with the function name and end in
one of: `no such file`, `no such directory`, `permission denied`,
`it is a directory`, `the path leaves the directory the program may use`,
`invalid path`, `too many open files`, and for directories `it exists already`,
`the directory is not empty`, `it is not a directory`,
`the directory above it does not exist`. To treat a missing file as empty, ask
`file_exists(path)` first rather than matching the text.

Only `Str` can be printed: write `print("n = " + Str(n))`.
Building a long string with repeated `+` is quadratic; collect parts in a
`[Str]` and call `join`.

### Threads and channels

Native programs (the C back end) can run functions at the same time in one
process. Threads share no memory: every thread has its own heap and its own
garbage collector (a collection in one thread never stops another), and a value
sent from one thread to another arrives as a copy. There are no locks to take
and no data races to have.

| Function | Meaning |
|---|---|
| `thread_start(f: fn()) -> Thread` | runs `f` in a new thread; `f` gets copies of the values it captured. Calling `thread_start` needs the effects of `f`: `thread_start(fn() uses io { print("x") })` needs `uses io` |
| `thread_wait(t)` | waits until the thread has ended; each thread is waited for once (a second wait panics) |
| `thread_done(t) -> Bool` | whether it has ended (it still has to be waited for) |
| `chan_new() -> Chan<T>` | a new empty channel; give the type: `let c: Chan<Int> = chan_new()` |
| `chan_send(c, v)` | puts a copy of `v` at the end; never waits; panics if the channel is closed |
| `chan_recv(c) -> T?` | takes the oldest value, waiting until there is one; `none` once the channel is closed and empty |
| `chan_recv_for(c, ms) -> T?` | the same, but waits at most `ms` milliseconds (`0`: does not wait) |
| `chan_close(c)` | no more values may be sent; values already sent can still be taken |
| `chan_len(c) -> Int` | the number of values waiting |
| `chan_recv_any(cs: [Chan<T>]) -> (Int, T)?` | waits for a value in any of the channels (at most 256); the index of its channel and the value; `none` once every channel is closed and empty. Channels are searched from a rotating start, so a busy channel does not starve the others |
| `chan_recv_any_for(cs, ms) -> (Int, T)?` | the same, but waits at most `ms` milliseconds |
| `thread_wait_all(ts: [Thread])` | waits for every thread of the list |

```
let results: Chan<Int> = chan_new()
let ts: [Thread] = []
for w in 0..4 {
  push(ts, thread_start(fn() { chan_send(results, work(w)) }))
}
var total = 0
for _ in 0..4 { total += unwrap(chan_recv(results)) }
for t in ts { thread_wait(t) }
```

- A `Chan` or a `Thread` captured by a thread's function, or sent in a channel,
  still names the same channel or thread. Files, connections, listeners,
  devices and background programs are ids of the process too: one opened in a
  thread can be used in another.
- The function given to `thread_start` follows the rule for anonymous
  functions: it may capture `let` variables only, never a `var`.
- Copying a value costs time in proportion to its size (a cycle is copied as a
  cycle). Send what the other thread needs, not a whole state.
- A panic or another trap in any thread stops the whole program (status 3).
  When `main` returns, the program ends even if threads still run.
- At most 256 threads may be running or waiting to be waited for, and 4096
  channels may be open (a channel that is closed and empty is given back).
- A thread's stack is 2 MB; the depth limit is the same as in `main`.
- `memory_bytes()` and `memory_peak_bytes()` count the values of the calling thread.
- WebAssembly and JavaScript programs have no threads: the compiler refuses a
  program that uses them for `--target=wasm` or `--target=js` (E0402).

## 11. Runtime errors (traps)

A trap stops the program. The host reports the kind and the source location,
e.g. `runtime error: index out of bounds at line 12` (or `at lib/util.ink:12`
for an imported file).

`integer overflow` · `division by zero` · `index out of bounds` ·
`pop from empty array` · `unwrap of none` · `panic: <message>` ·
`shift amount out of range` · `invalid array length` ·
`float out of Int range (or NaN) in Int(x)` · `stack overflow`

A trap inside a standard function (`substr` out of range, ...) is reported at
the line where the program called it. Programs started with `ink run` or
`ink test` also print the call path, innermost call first:

```text
app.ink: runtime error: index out of bounds at line 2
  called from line 6
  called from line 9
```

(For your own C build, compile the generated file with `-DINK_TRACE`.)

### What costs time

- `Int`, `Float` and `Bool` values are plain machine values. Strings, arrays,
  structs, enum values with a payload and function values are objects on the
  garbage-collected heap: creating one allocates.
- An array of structs is an array of references to separate objects. Parallel
  arrays of `Int` / `Float` (one per field) are much faster to fill and scan.
- A call through a function value (also a function stored in a struct field,
  as a comparison passed to a generic container) is an indirect call that is
  not inlined. A direct call to a named function can be.
- Keep `T?` / `T!` results and their unwrapping out of the innermost loop
  where a plain value will do.
- Checked arithmetic and index checks are cheap, and the compiler removes
  those it can prove unnecessary (a `for i in 0..len(xs)` loop indexing `xs`).
  `+% -% *%` are not faster than `+ - *`.
- `push` grows an array geometrically (appending n elements is linear in
  total); `[value; n]` creates an array of n elements at once.
- Building a string with repeated `+` copies it each time: collect the parts
  in an array and use `join`.
- Native code from `ink run`, `ink test` and `ink build --exe` costs the same at
  run time (call paths are found from the stack only when a trap happens);
  with `INK_BACKEND=c`, `ink build --exe` compiles with `-O2` while `ink run` and
  `ink test` use `-O1` and record call paths, so time the `--exe` build.

Memory: every string, array and struct is a separate object with its own
header, and memory is only reclaimed by the garbage collector, whose work
grows with the amount of live data. Holding a large input as an array of rows
of strings takes many times the size of the text (a 10 MB CSV file held as
200,000 rows of fields took about 190 MB), and with a very large live heap
running time grows faster than the data. `memory_peak_bytes()` tells a native
program how much its values took at most. Where the data allows it, process
each record as it is read (`file_open` and `file_read_line`) and keep only
the aggregates, and write large outputs in pieces (`file_write`).

In one measurement (shortest paths on a graph of 200,000 nodes) replacing
arrays of structs and a generic heap ordered by a function value with flat
`[Int]` arrays and a direct comparison made the program 4.9 times faster.

## 12. Compiler diagnostics

`ink check --json file.ink` prints:

```json
{ "ok": false, "file": "a.ink", "diagnostics": [
  { "code": "E0300", "severity": "error", "message": "type mismatch: expected Float, found Int",
    "file": "a.ink", "line": 3, "col": 18,
    "hint": "convert explicitly with Float(x), or write the literal with a decimal point (e.g. 1.0)" } ] }
```

`ink check --brief file.ink` prints the same diagnostics in about a third of the tokens, one line
each — `CODE@LINE:COL message`, then `; hint: …` when there is one; a diagnostic in an imported file
names it (`CODE@lib.ink:LINE:COL …`). The same error at several places (same code, message and
file) is shown once, with the other lines: `… (also on lines 45, 46)`; so is it in the text form.
`--json` lists every diagnostic:

```text
E0300@3:18 type mismatch: expected Float, found Int; hint: convert explicitly with Float(x), or write the literal with a decimal point (e.g. 1.0)
```

| Code | Meaning |
|---|---|
| E0001–E0005 | lexical: bad character, unterminated string, bad escape, forbidden invisible character, integer literal out of range |
| E0100, E0101 | syntax error; nesting or generic instantiation too deep |
| E0200 | undefined name |
| E0201 | duplicate definition |
| E0202 | shadowing is not allowed |
| E0203 / E0204 / E0205 | unknown type / field / enum variant |
| E0206 | reserved name (`__...`) |
| E0207 | bad `import` (file not found, invalid path) |
| E0300 | type mismatch |
| E0301 | wrong number of arguments, type arguments or pattern bindings |
| E0302 | not callable, or a type / built-in used as a value |
| E0303 | operator or built-in not defined for this type |
| E0304 | cannot infer a type (`[]`, `none`, `err(...)` without context) |
| E0305 | unused value: a result `T!` that is dropped, or an expression without effect |
| E0306 | missing `return` |
| E0307 | assignment to something immutable |
| E0308 / E0309 | non-exhaustive match / duplicate or unreachable arm |
| E0310 | `break` / `continue` outside a loop |
| E0311 | invalid `main` (signature, generic, or defined in an imported file); `pub` on a generic function |
| E0312 | nested optional `T??` |
| E0313 | constant is not a literal |
| E0314 | expression has no value (call of a function without return type, or `panic(...)` used as a value) |
| E0315 | wrong argument style (struct fields are named, function arguments are positional) |
| E0316 | `try` outside a function returning `T!` (allowed in `main`) |
| E0317 | anonymous function uses a mutable variable of the enclosing function |
| E0318 | cannot infer a type parameter |
| E0319 | a string literal contains `${name}`: there is no string interpolation |
| E0400 / E0401 | missing effect in signature / unknown effect |
| E0402 | the `net` effect is used in a program built for a target without sockets (WebAssembly, JavaScript) |

`ink explain E0300` prints what a code means and how to fix it, with a small
program that triggers it and the corrected program.

An error inside generic code is reported once, with the instantiation that
revealed it appended to the message, e.g. `(in add<Bool>)`.

## 13. Notes for code generators

`ink guide` prints a one-page version of this reference: its core, with
`ink guide TOPIC` for one subject (`files`, `proc`, `net`, `dev`, `ffi`, `threads`,
`json`, `dates`, `feedback`) and `ink guide all` for everything. `ink doc NAME` prints
the signature of a built-in function, `ink test file.ink` runs the
functions named `test_...` of a file and reports each result: `--brief` only the
failures and a line of counts per file (`a_test.ink: 40 passed, 0 failed`), `--json`
every result.

`ink feedback --kind=KIND --title=TEXT --body=TEXT [--file=F] [--agent=NAME]`
prepares a report to the maintainers of Ink: the kind (`bug`, `diagnostic`,
`docs`, `missing`, `friction`, `other`), what happened, the compiler version and
platform, and with `--file` the program and its diagnostics. It prints the report
and a link to the repository's issue form with the fields filled in, and sends
nothing; `--out=FILE` also writes the issue body to a file, for any GitHub tool.
Any model or person may report and names itself with `--agent`. `--submit` files
it as a GitHub issue labelled `ai-feedback` with the GitHub CLI
(`gh issue create`) when that is installed; `--json` prints `title`, `labels`, `body`, `url`,
`submitted` and `issue` (the new issue's address). `INK_FEEDBACK_AGENT` gives a
default for `--agent`; `INK_FEEDBACK_REPO` names another repository. Exit status:
0, or 2 for a usage error or a failed submission.

`ink test --json` prints one object for one file, and an array of such objects
for several files:

```text
{ "ok": false, "file": "a_test.ink", "passed": 2, "failed": 1,
  "tests": [ { "name": "test_x", "ok": false, "status": 3,
               "error": "runtime error: index out of bounds at line 15",
               "path": "called from line 20", "output": "what the test printed" } ] }
```

`status` is the exit status of the test: 0 passed, 3 a trap or panic, 1 the
test returned an error, -1 it ran out of time. A file that does not compile
gives the object of `ink check --json` (`"diagnostics"` instead of `"tests"`);
a file that cannot be read or has no tests gives
`{ "ok": false, "file": ..., "error": "..." }`. The other files are still
tested. Exit status: 0 all passed, 1 a test failed or a file did not compile,
2 a file could not be read or has no tests.


Things that differ from the languages Ink resembles:

- Types are `Int Float Bool Str` (capitalized). Strings use double quotes;
  single quotes are one-byte character literals of type `Int`.
- Struct construction is `Name(field: value, ...)`, never `Name { ... }`.
- Variants are always qualified: `Color.Red`, in expressions and in patterns.
- No methods on types: functions are free functions such as `len(xs)`, `push(xs, v)`,
  `map_get(m, k)`. `xs.len()` is accepted as another spelling of `len(xs)`.
- Anonymous functions are `fn(x: Int) -> Int { return x + 1 }`; there is no
  arrow syntax and no implicit return.
- No traits, interfaces, classes or overloading: pass the operations a generic
  function needs as function values (section 4, "Generic code that needs operations").
- Type arguments are never written at calls (`map(xs, f)`, not `map<Int>(xs, f)`).
- No `else` on loops, no `if` as an expression (use `c ? a : b`), no `++`/`--`, no string interpolation,
  no implicit truthiness, no `null`/`nil`.
- `for i in a..b` is the counting loop; there is no C-style `for`.
- `let` is immutable; use `var` for anything assigned later.
- `abs`, `min`, `max` take `Int`s; for `Float`s use `fabs`, `fmin`, `fmax`. The
  natural logarithm is `ln`. There is no `pi` constant: declare
  `const PI: Float = 3.141592653589793`.
- Your own function may have the name of a standard function (`min`, `join`,
  `print`, ...): the program then uses yours, and the standard library keeps
  using its own. Only the names the compiler itself implements cannot be
  redefined (E0201): `len push pop unwrap panic assert ok err exit sqrt floor ceil`
  and the types `Int Float Bool Str`. The same holds inside a module, and a
  local variable may have the name of any standard function. Your own struct
  or enum may likewise have the name of a standard type (`Map`, `Device`,
  ...); the standard functions for that type are then of no use to you.
- Ignoring a non-`Unit` result needs `let _ = ...`.
- I/O functions require the matching `uses` on the calling function and every
  caller up to `main`.
- When the compiler reports an error, apply the `hint`: it is written to be
  directly actionable.

## 14. Grammar

```
program   = item*
item      = "import" STRING
          | ["pub"] "fn" NAME [tparams] "(" [param ("," param)*] ")" ["->" type] [uses] block
          | "struct" NAME [tparams] "{" (["var"] NAME ":" type [","])* "}"
          | "enum" NAME [tparams] "{" (NAME ["(" type ("," type)* ")"] [","])* "}"
          | "const" NAME ":" type "=" literal
tparams   = "<" NAME ("," NAME)* ">"
uses      = "uses" NAME ("," NAME)*
param     = NAME ":" type
type      = (NAME ["<" type ("," type)* ">"] | "[" type "]" | "(" type ")") ("?" | "!")*
          | "fn" "(" [type ("," type)*] ")" ["->" type] [uses]
block     = "{" stmt* "}"
stmt      = ("let" | "var") NAME [":" type] "=" expr
          | lvalue ("=" | "+=" | "-=" | "*=" | "/=" | "%=") expr
          | "if" expr block ("else" "if" expr block)* ["else" block]
          | "while" expr block
          | "for" NAME "in" expr [".." expr] block
          | "match" expr "{" (pattern block)* "}"
          | "return" [expr] | "break" | "continue"
          | expr
lvalue    = NAME | expr "[" expr "]" | expr "." NAME
pattern   = NAME "." NAME ["(" NAME ("," NAME)* ")"] | "some" "(" NAME ")" | "none"
          | "ok" "(" NAME ")" | "err" "(" NAME ")" | "_"
expr      = unary (BINOP unary)*                      (precedence: section 6)
unary     = ("-" | "!" | "try") unary | postfix
postfix   = primary ("(" [arg ("," arg)*] ")" | "[" expr "]" | "." NAME)*
arg       = [NAME ":"] expr
primary   = INT | CHAR | FLOAT | STRING | "true" | "false" | "none" | "some" "(" expr ")"
          | NAME | "(" expr ")" | "[" [expr ("," expr)*] "]" | "[" expr ";" expr "]"
          | "fn" "(" [param ("," param)*] ")" ["->" type] [uses] block
```

## 15. Compilation model

Three back ends produce programs with identical behaviour (the test suite and
a differential fuzzer run programs on all of them):

- **WebAssembly (`--target=wasm`).** One standard module using the GC proposal: all
  Ink values are numbers or garbage-collected references; there is no pointer
  arithmetic and no hand-managed memory to corrupt, and the engine's validator
  re-checks the module's types. It exports `_start` (= `main`), every `pub fn`,
  a 64 KiB scratch `memory` used only for host I/O, and `__trap_kind` /
  `__trap_line`. Requirements: any engine with WebAssembly GC (Chrome/Edge 119+,
  Firefox 120+, Safari 18.2+, Node 22+, Deno, Bun, wasmtime with GC enabled).
- **JavaScript (`--target=js`).** One ES2020 module for hosts without
  WebAssembly GC. `Int` is a checked 64-bit integer: a JavaScript number while
  the value fits exactly (up to 2^53 in size), a BigInt beyond that. Exported
  functions take and return BigInt for `Int`.

- **Native (`--target=native`, `--os=windows|linux`).** An x86-64 executable
  written by the compiler itself: PE for Windows, ELF for Linux (static; a
  program that uses `ffi` is linked dynamically against the system's C library
  for `dlopen`). It is the WebAssembly module above translated to machine code,
  with a runtime of its own (garbage collector, threads, files with the
  sandbox, processes, sockets, devices, FFI) on Linux system calls or the
  Windows API. `ink run`, `ink test` and `ink build --exe` use it on x86-64
  Windows and Linux unless `INK_BACKEND=c`. `--trace` makes a trap print the
  call path (as `ink run` and `ink test` do); `--no-sandbox` gives the program
  the whole file system.
- **C (`--target=c`).** One self-contained C99 source file including its
  runtime (a precise mark-and-sweep garbage collector, checked arithmetic,
  bounds checks and a stack-depth check). `cc -O2 -ffp-contract=off out.c -o app`
  gives a native executable with no engine or host. Differences: there is no engine to
  re-validate the code and no host to restrict capabilities at run time (only
  the effects the program declares are compiled in; file access is limited to
  regular files below the current directory); only `main` is built (`pub` has
  no effect); the recursion limit is lower.

The first two reach the host only through WASI preview-1 shaped functions, and import a
function only if the program uses the matching effect: `fd_write`/`fd_read`
(`io`, and file contents for `fs`), `path_open`/`fd_close` (`fs`),
`clock_time_get` (`time`), `args_sizes_get`/`args_get` (`env`), `random_get`
(`rand`). A program without effects has no imports at all.

### Calling a compiled module from JavaScript

`ink build lib.ink --target=js -o lib.mjs` gives an ES module whose default
export is `instantiate(wasi)`. It returns an object with every `pub fn` of the
program (a `pub fn` of a file imported `as m` is named `"m.name"`), `_start`
(the `main` function, if there is one), `memory`, `__trap_kind` and
`__trap_line`.

```js
import instantiate from './lib.mjs';
const lib = instantiate({});                 // {} is enough for a program without effects
lib.add(2n, 3n);                             // 5n
new TextDecoder().decode(lib.shout('hi'));   // 'HI!'
```

| Ink type | Argument from JavaScript | Result in JavaScript |
|---|---|---|
| `Int` | BigInt, or a whole number | BigInt |
| `Float` | number | number |
| `Bool` | boolean | boolean |
| `Str` | string (encoded as UTF-8) or Uint8Array | Uint8Array of the bytes |
| `[T]` | array, elements as in this table | array, elements as in this table |
| `T?` | `null` or the value | `null` or the value |
| `T!` | not converted | `{ e: null, v: value }` or `{ e: Uint8Array, v: undefined }` |
| struct | not converted | object with the fields in order as `f0`, `f1`, ... |

- Inside `T!` and structs, values are in the internal form: an `Int` is a
  number while it fits exactly and a BigInt beyond that.
- A trap throws an `Error` whose `inkTrap` property is true. Then
  `__trap_kind.value` is the kind (1 integer overflow, 2 division by zero,
  3 index out of bounds, 4 pop from empty array, 5 unwrap of none, 6 panic,
  7 shift amount, 8 array length, 9 Float to Int, 10 stack overflow) and
  `__trap_line.value` the line (plus 1048576 times the index of the file, 0
  for the root file).
- A program with effects needs the functions of WASI preview 1 that it uses,
  as a flat object: `instantiate({ fd_write(fd, iovs, n, written) { ... }, ... })`,
  working on `memory.buffer` of the returned object. `instantiate.imports`
  lists their names and `instantiate.capabilities` the effects.

A `--target=wasm` module exports the same names. There `Int` is always a
BigInt, `Bool` comes back as 0 or 1, and strings, arrays, structs, optionals
and results are references that JavaScript can pass back to exported functions
but cannot create or look into. A module with `pub` functions therefore also
exports helpers for strings and for arrays of `Int`, `Float` and `Str`:

| Export | Meaning |
|---|---|
| `ink_str_new(n)`, `ink_str_len(s)`, `ink_str_get(s, i)`, `ink_str_set(s, i, byte)` | a string of `n` zero bytes; its length; read and write one byte |
| `ink_ints_new()`, `ink_ints_push(a, v)`, `ink_ints_len(a)`, `ink_ints_get(a, i)` | a `[Int]` |
| `ink_floats_new()`, `ink_floats_push(a, v)`, `ink_floats_len(a)`, `ink_floats_get(a, i)` | a `[Float]` |
| `ink_strs_new()`, `ink_strs_push(a, s)`, `ink_strs_len(a)`, `ink_strs_get(a, i)` | a `[Str]` |

```js
const x = (await WebAssembly.instantiate(bytes, {})).instance.exports;
function toInk(text) {
  const b = new TextEncoder().encode(text), s = x.ink_str_new(BigInt(b.length));
  b.forEach((v, i) => x.ink_str_set(s, BigInt(i), BigInt(v)));
  return s;
}
function fromInk(s) {
  const b = new Uint8Array(Number(x.ink_str_len(s)));
  for (let i = 0; i < b.length; i++) b[i] = Number(x.ink_str_get(s, BigInt(i)));
  return new TextDecoder().decode(b);
}
fromInk(x.shout(toInk('hi')));               // 'HI!'
```

For other types (structs, optionals, results) export your own functions that
take them apart, or use the JavaScript build. Effects are imported from the
module `wasi_snapshot_preview1`.
