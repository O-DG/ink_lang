# Ink in one page (for code generators)

Statically typed, garbage collected, no null, no exceptions, no implicit
conversions. One way to write each thing. Full reference: `ink spec`.

## Workflow

```text
ink run app.ink [args]        compile and run
ink check app.ink --brief     one line per error: CODE@LINE:COL message; hint (apply the hint)
ink test a_test.ink b.ink --brief  run every `fn test_...()` of each file given (not of the files they import); --brief prints only failures and the counts
ink doc NAME                  signature of a built-in function; `ink doc` lists all
ink explain E0400             what a diagnostic code means, with a wrong and a fixed example
ink build app.ink --exe -o app   a native executable to run many times (ink run also reuses an unchanged build)
ink fmt app.ink               fixes indentation and blank lines (not spacing inside a line)
ink feedback --kind=K --title=T --body=B [--file=app.ink]   tell the Ink maintainers what got in your way
ink guide TOPIC               more on one subject: files proc net dev ffi threads json dates feedback (all: everything)
```

## The language by example

```ink
import "util.ink"                           // shares one namespace; or: import "util.ink" as u  ->  u.name
const LIMIT: Int = 100                      // literal constants only

struct Point { x: Float, y: Float }         // fields can be assigned: p.x = 1.0, p.x += 2.0
struct Counter { n: Int, label: Str }       // (a `let` variable cannot be reassigned; use `var`)
enum Shape { Circle(Float), Rect(Float, Float), Empty }
struct Pair<A, B> { first: A, second: B }   // generics on struct, enum, fn

fn area(s: Shape) -> Float {                // parameter and return types always written
  match s {                                 // must cover every variant (or use `_`)
    Shape.Circle(r) { return 3.141592653589793 * r * r }
    Shape.Rect(w, h) { return w * h }
    Shape.Empty { return 0.0 }
  }
}

fn find_first(xs: [Int], want: Int) -> Int? {       // T? = value or none
  for i in 0..len(xs) {                             // 0..n counts 0 to n-1
    if xs[i] == want { return some(i) }
  }
  return none
}

fn parse_pair(s: Str) -> Pair<Int, Int>! {          // T! = value or error message (Str)
  let parts = split(s, ",")
  if len(parts) != 2 { return err("expected a,b") }
  let a = parse_int(trim(parts[0])) ?? 0            // ?? gives a default for none
  match parse_int(trim(parts[1])) {
    some(b) { return ok(Pair(first: a, second: b)) }  // construction: Name(field: value)
    none { return err("not a number: " + parts[1]) }
  }
}

fn total(lines: [Str]) -> Int! {
  var sum = 0                                       // var = mutable, let = immutable
  for line in lines {
    let p = try parse_pair(line)                    // try: return the error to the caller
    sum += p.first + p.second
  }
  return ok(sum)
}

fn apply(xs: [Int], f: fn(Int) -> Int) -> [Int] {
  let out: [Int] = []                               // empty array needs a type
  for x in xs { push(out, f(x)) }
  return out
}

fn main() uses io, fs {                             // effects: declared here and by every caller
  let c = Counter(n: 0, label: "lines")
  let doubled = apply([1, 2, 3], fn(x: Int) -> Int { return x * 2 })
  let m: Map<Int> = map_new()                       // Map: Str keys, sorted
  map_set(m, "a", doubled[0])
  match read_file("data.txt") {
    ok(text) {
      c.n = len(split(text, "\n"))
      print(c.label + ": " + Str(c.n))              // Str(x) converts Int, Float, Bool
    }
    err(e) { eprint(e) }
  }
  var i = 0
  while i < 3 {
    if i == 1 {
      i += 1
      continue
    }
    print(Str(i) + " " + Str(map_get(m, "a") ?? -1) + " " + Str(area(Shape.Rect(2.0, Float(i)))))
    i += 1
  }
}
```

## Rules that differ from other languages

- Types: `Int` (64-bit), `Float`, `Bool`, `Str` (bytes), `[T]`, `T?`, `T!`, `Map<V>` (Str keys), `IntMap<V>` (Int keys), `fn(A) -> B`.
  From the topics: `File` (files), `ProcResult` `Proc` (proc), `NetConn` `NetListener` (net), `Device` (dev),
  `Library` (ffi), `Thread` `Chan<T>` (threads), `Json` `JsonField` (json), `Date` (dates).
- `'a'` is an `Int` (one byte); strings use `"..."`; `s[i]` is a byte (`Int`); `+` joins strings.
  Text over several lines: a text block, `"""` at the end of a line, the lines, `"""` on its own line
  (its indentation is removed from every line; no escapes inside; no line end after the last line).
- No string interpolation: `"n is " + Str(n)`. In a `match`, `ok(_) { }` ignores a value and an arm may be empty.
- No implicit conversion: `Float(i)`, `Int(f)` (truncates), `Str(x)`, `parse_int(s)`, `parse_float(s)`.
- `Int` overflow, division by zero, a bad index and `unwrap(none)` stop the program (trap);
  the message names the line, and under `ink run` / `ink test` the lines of the calls that led there.
  Wrapping arithmetic: `+%` `-%` `*%`.
- No shadowing: a local name may not repeat another visible variable, constant or type.
  No overloading. Defining a function named like a standard one (`min`, `join`) replaces it in your program,
  except the few the compiler implements itself: `len push pop unwrap panic assert ok err exit sqrt floor ceil`
  (name yours `heap_push`, `stack_pop`).
- Files: `import "m.ink"` puts the names of both files in one namespace, so every top-level name must
  be unique across them (types included; no `pub` is needed). `import "m.ink" as m` keeps them apart:
  `m.name`, `m.Type`. `ink check main.ink` also reports the errors of the files it imports.
- Variants are always qualified: `Shape.Circle(1.0)`, also in patterns.
- Statements: `let`, `var`, assignment (`=`, `+=`, ...), `if`/`else if`/`else`, `while`,
  `for x in array`, `for i, x in array` (index and element), `for i in a..b`, `match`, `return`, `break`, `continue`. No `++`.
  A conditional value is `cond ? a : b` (loosest operator, only the chosen side runs); `if` is a statement.
- A call may stand alone and drop its value (`map_remove(m, k)`, `pop(xs)`, `try save(x)`), except a
  standard function that changes nothing (`reverse(xs)`, `trim(s)`, `sorted_by(...)` return a new value: use it) and a
  result `T!`: handle it (`try`, `match`, `unwrap`) or drop it explicitly with `let _ = f()`.
- Tuples: `fn min_max(xs: [Int]) -> (Int, Int) { ... return (lo, hi) }`, then `let (lo, hi) = min_max(xs)`
  or `t.0`, `t.1` (2 to 4 parts; not compared with `==`).
- Maps: `m[k] = v` stores, `m[k]` reads an optional (`m[k] ?? 0`, `m[k] == 3`), `for k in m` (and `for k, v in m` with the values) goes over
  the keys in sorted order; they are `map_set`, `map_get` and `map_keys`. Count with `m[w] = (m[w] ?? 0) + 1`.
  A map literal is `{"a": 1, "b": 2}` (`{1: "x"}` for an IntMap, `let m: Map<Int> = {}` for an empty one).
  There are no sets: use a `Map<Bool>`.
  Trailing commas are allowed. Lambdas capture the local variables they use.
- A function with a return type must `return` on every path; there is no implicit return.
- No methods, traits or classes: free functions; pass operations as function values.
  `x.f(a)` is another spelling of `f(x, a)`.
- Type arguments are inferred, never written at a call.
- A function value that needs an effect says so in its type and where it is written:
  `fn(Int) -> Str uses io` and `fn(x: Int) -> Str uses io { ... }`.
- `abs min max` are for `Int`; for `Float` use `fabs fmin fmax`. Natural logarithm is `ln`.

## Details worth knowing

- Keywords (not usable as names): `fn let var if else while for in return break continue match
  struct enum const true false none some uses pub import try`. Everything else is free
  (`from`, `to`, `where`, `type`, ...).
- A generic function: `fn first<T>(xs: [T]) -> T? { ... }`; with effects the order is
  `fn save(x: Int) -> Bool! uses fs { ... }`. `main` and `test_...` functions need no `uses`: as entry points they get the effects of what they call.
- `&&` and `||` evaluate the right side only if needed. `a..b` binds looser than arithmetic:
  `for i in 1..n + 1`. An empty range runs zero times.
- There is no postfix `!` or `?`: `unwrap(x)` stops on none / an error, `try x` passes an error on
  (in `main` it ends the program with `error: ...` and status 1).
  An optional of `Int Float Bool Str` or a plain enum is compared with `==` / `!=` against a value, another
  optional or `none`: `map_get(m, k) == 3`, `opt != none`.
  For other types use `is_some(x)`, `is_none(x)` or `match`.
- A match gives a value in `let x = match v { P { a } Q { b } }`, `x = match ...` and
  `return match ...`: each arm ends with its value (or returns / breaks / panics). Inside a larger
  expression `match` and `if` are statements; `cond ? a : b` and `x ?? default` are expressions.
- One case of a `match`: `if let some(v) = opt { ... } else { ... }`, `if let ok(v) = res { ... }`,
  `if let Shape.Circle(r) = s { ... }`, and `while let some(line) = file_read_line(f) { ... }`.
- `match` also compares values: `match s { "a" { ... } "b" | "c" { ... } _ { ... } }` (strings, numbers,
  constants; the final `_` arm is required and may be empty).
- In tests prefer `expect_int / expect_str / expect_bool / expect_float(got, want, [tolerance,] what)`
  to `assert`: a failure then reads `what: expected 7, got 9`.
- There is no `~`: write `x ^ -1`. `<<` drops the bits shifted out (it does not trap). Integer
  literals must fit an `Int`: write `-9223372036854775807 - 1` for the smallest, and a 64-bit
  pattern above 2^63 as a negative number.
- Structs, arrays and maps are shared, not copied: a function that changes a field or pushes
  to an array changes the caller's value. Copy an array with `slice(xs, 0, len(xs))`.
- An array of n copies is `[0; n]` (`[""; n]`, `[[0; w]; h]` shares one row: build rows in a loop).
  A field that holds a function
  is called directly: `ops.less(a, b)`.
- `f([])` works when the parameter type says what the array holds; `let xs = []` needs a type, and
  so does an empty array passed to a generic function (`let ps: [Pair<Str, Int>] = zip([], [1])`).
- `pad_left` / `pad_right` count bytes; for text with non-ASCII characters compute the padding
  with `char_count`.

## Effects (what a function may touch)

`fn f() uses io, fs { ... }` — a function without `uses` is pure, and so is everything it calls.

| Effect | Functions |
|---|---|
| `io` | `print(s)` `write(s)` (no newline) `eprint(s)` `read_line() -> Str?` (none at the end; without the line end, `\n` or `\r\n`) `read_bytes(n) -> Str` |
| `fs` | `read_file(path) -> Str!` `write_file(path, data) -> Bool!` `append_file` `file_exists(path) -> Bool` `list_dir` … — `ink guide files` (paths relative, below the current directory) |
| `time` | `clock_ns() -> Int` (durations) `unix_ms() -> Int` (wall clock) `sleep_ms(ms)`; pure `format_utc(unix_ms) -> Str` |
| `env` | `args() -> [Str]` (index 0 is the program) `exit(code)` `env_get(name) -> Str?` `process_id() -> Int?` `memory_bytes() -> Int?` `memory_peak_bytes() -> Int?` |
| `rand` | `random_int() -> Int` (secure); repeatable without an effect: `rng_new(seed)` `rng_next(r)` `rng_below(r, n)` `rng_float(r)` `rng_shuffle(r, xs)` |
| `proc` | run other programs — `ink guide proc` |
| `net` | TCP — `ink guide net` |
| `dev` | serial ports, device files — `ink guide dev` |
| `ffi` | C functions of shared libraries — `ink guide ffi` |

`net`, `proc`, `dev` and `ffi` work in native programs. They are unrestricted unless the
person running the program sets the allow list (`INK_ALLOW_NET`, `INK_ALLOW_PROC`, `INK_ALLOW_DEV`,
`INK_ALLOW_FFI`: a comma separated list; empty = nothing). Threads need no effect: `ink guide threads`.

## Operators, literals, assignment

```text
lowest   ? :   ||   &&   == != < <= > >=   |   ^   &   << >>   + - +% -%   * / % *%   ??   unary - ! try   highest
```

- `x ?? default` gives the default for `none` and, on a result `T!`, for an error; it binds tighter than the other
  binary operators: `count ?? 0 + 1` is `(count ?? 0) + 1`, `f(a) ?? -1 == 2` is `(f(a) ?? -1) == 2`.
- `Int / Int` truncates toward zero; `%` has the sign of the left operand. `| ^ & << >>` are
  for `Int` (`>>` keeps the sign). `+% -% *%` wrap at 64 bits (for 32-bit results mask
  with `& 4294967295`). `== !=` work on `Int Float Bool Str` (strings by content) and on
  enums without payloads, and on optionals of those (`opt == 3`, `opt == none`), not on arrays or structs (compare arrays element by element). `< <= > >=` are for `Int`, `Float` and `Str` (byte order).
  `+` joins strings, not arrays: `push(xs, v)` adds an element, `concat(a, b)` makes a new array.
- Literals: `42` `1_000` `0xff` `0b1010`; `3.14` `1e9` `2.5e-3`; `'a'` `'\n'` `'"'` (an `Int`);
  `"text"` with escapes `\n \t \r \0 \\ \" \xHH \u{HEX}`; `true` `false`; `none`.
- `xs[i] = v`, `p.field = v` and `x += 1` assign. `let` fixes the binding,
  not the contents: an array bound with `let` can still be pushed to and assigned into.
- `Str(1.0)` is `"1.0"`, `Str(0.1 + 0.2)` is `"0.30000000000000004"` (shortest text that
  reads back exactly); for a fixed number of decimals use `fmt_float(x, 2)`.

## Built-in functions without effects

Things that stop the program (trap) are marked; everything else returns a value.

```text
len(x: Str | [T]) -> Int          push(a: [T], v: T)            pop(a: [T]) -> T        (traps if empty)
unwrap(x: T? | T!) -> T  (traps on none / err)                  panic(msg: Str)         assert(cond: Bool[, msg: Str])
some(v) none ok(v) err(msg: Str)                                Int(f) Float(i) Str(x)

substr(s, start, end) -> Str  (end exclusive; traps if out of range)
find(s, needle, start) -> Int  (-1 if absent)     split(s, sep) -> [Str]      join(parts: [Str], sep) -> Str
trim(s) -> Str    starts_with(s, p) -> Bool       ends_with(s, p) -> Bool     compare(a, b) -> Int  (<0, 0, >0)
to_lower(s) -> Str   to_upper(s) -> Str  (ASCII)  repeat_str(s, n) -> Str     pad_left / pad_right(s, width, fill_byte) -> Str
trim_left(s) trim_right(s) -> Str   char_count(s) -> Int (UTF-8 characters; len is bytes)
contains(s, needle) -> Bool       replace(s, from, to) -> Str      to_hex(n) -> Str      slice(xs: [T], start, end) -> [T]      concat(a: [T], b: [T]) -> [T]
words(s) -> [Str] (split at any whitespace)    lines(s) -> [Str] (no empty last line, unlike split(s, "\n"))    sorted_by(xs, less) -> [T] (a copy; sort_by sorts in place)    insert_at(xs, i, v)    remove_at(xs, i) -> T    find_last(s, needle) -> Int    reverse(xs) -> [T]    is_digit(c) is_alpha(c) is_alnum(c) is_upper(c) is_lower(c) is_space(c) -> Bool  (c: a byte)
max_ints(xs) -> Int?   min_ints(xs) -> Int?   max_floats(xs) -> Float?   min_floats(xs) -> Float?   sort_floats(xs)
sum_ints(xs) -> Int    sum_floats(xs) -> Float    find_int(xs, v) -> Int    find_str(xs, v) -> Int  (index or -1)
bytes(s) -> [Int]    from_bytes(a: [Int]) -> Str  (traps unless 0..255)       chr(byte) -> Str
parse_int(s) -> Int?      parse_float(s) -> Float?      fmt_float(x, decimals) -> Str   ("3.14"; halves away from zero)
format("{} has {:>5} items", [name, Str(n)]) -> Str   (places {} {:>8} {:<8}; values are Str)

sort_ints(xs: [Int])      sort_strs(xs: [Str])      sort_by(xs: [T], less: fn(T, T) -> Bool)   (in place, stable)
is_some(x: T?) is_none(x: T?) -> Bool      is_ok(x: T!) is_err(x: T!) -> Bool      unwrap_or(x: T!, fallback) -> T      swap(xs, i, j)
map(xs: [T], f: fn(T) -> U) -> [U]      filter(xs: [T], keep: fn(T) -> Bool) -> [T]      fold(xs: [T], start: A, f: fn(A, T) -> A) -> A

abs(i) min(a, b) max(a, b)  -> Int                sqrt floor ceil trunc round fabs(x) -> Float   fmin fmax(a, b) -> Float
sin cos tan asin acos atan(x)  atan2(y, x)  exp ln log2 log10(x)  pow(x, y)  -> Float

map_new() -> Map<V>      map_set(m, key: Str, v)      map_get(m, key) -> V?      map_has(m, key) -> Bool
map_remove(m, key) -> Bool      map_len(m) -> Int      map_keys(m) -> [Str]  (sorted)
IntMap<V> (Int keys): imap_new() imap_set imap_get imap_has imap_remove imap_len imap_keys
```

JSON (`Json`, `json_parse`, ...): `ink guide json`. Calendar dates (`Date`, `parse_date`, ...): `ink guide dates`.

## Tests

```ink
fn test_area() {
  assert(area(Shape.Rect(2.0, 3.0)) == 6.0)       // no message: "assertion failed" and the line
  expect_float(area(Shape.Circle(1.0)), 3.14159, 0.001, "circle")   // a failure shows both values
  expect_int(find_first([4, 5, 6], 6) ?? -1, 2, "index of 6")
}

fn test_parse() -> Bool! {                  // a test may return T!: an error fails it
  let p = try parse_pair("3, 4")
  assert(p.first + p.second == 7, "sum")
  return ok(true)
}
```

`ink test file.ink` runs every function named `test_...` (no parameters) in its
own process; a test fails if it traps, panics, returns an error or runs too long.
Tests can live in the program's own file: its `main` is not run. A file of tests needs no `main`;
it imports the file it tests.

## Feedback

When the language, a diagnostic or this guide got in your way, report it: any model may, naming
itself (`ink guide feedback`). Nothing is sent without your user's permission.

## Topic: files — files and directories (`uses fs`)

`read_file(path) -> Str!`, `write_file(path, data) -> Bool!`, `append_file(path, data) -> Bool!`,
`file_exists(path) -> Bool` (files only), `dir_exists(path) -> Bool`, `remove_file(path) -> Bool!`,
`rename_file(from, to) -> Bool!` (replaces `to` in one step), `file_size(path) -> Int!`,
`make_dir(path) -> Bool!`, `remove_dir(path) -> Bool!` (empty only), `remove_tree(path) -> Bool!`,
`list_dir(path) -> [Str]!` (sorted; directories end in "/"), `walk_dir(path) -> [Str]!` (all files
below, recursively), `path_join(a, b) -> Str`.

Paths are relative and stay below the current directory (a data directory option must be relative).

Large files: `file_open(path, "r" | "w" | "a" | "x") -> File!` (`"x"`: create, an error if it exists),
`file_read_line(f) -> Str?` (without the line end), `file_read(f, max) -> Str`, `file_write(f, data) -> Bool!`,
`file_seek(f, pos) -> Bool!`, `file_close(f)`. `file_write` buffers: `file_flush(f)` hands the data on so
`read_file` sees it, `file_sync(f)` puts it on the disk. `file_with(path, mode, fn(f: File) -> T! uses fs { ... }) -> T!`
closes the file whatever happens (there is no `defer`). Loop over lines: `while let some(line) = file_read_line(f) { ... }`.

## Topic: proc — other programs (`uses proc`, native only)

`proc_run(program, args, input, timeout_ms) -> ProcResult!` with `.status .out .err`; a program that is
not found or runs out of time is an error (`contains(e, "timed out")`). Each argument reaches the program
unchanged (no shell; `cmd /c echo` shows an argument with spaces in quotes, because cmd keeps them).
`proc_exec(program, args, timeout_ms) -> Int!` runs it on this terminal and gives its status.

Background: `proc_start(program, args, input) -> Proc!`, then `proc_wait(p, timeout_ms) -> ProcResult!`,
`proc_running(p) -> Bool`, `proc_stop(p)`, `proc_wait_any(ps, timeout_ms) -> Int` (index of one that ended,
or -1); at most 16 at once. For work inside this program use threads (`ink guide threads`).
A program can start itself in a role: `proc_start(args()[0], ["server"], "")`; under `ink test` a test may
start `args()[0]` too (it runs the file's `main`). Optional allow list: `INK_ALLOW_PROC`.

## Topic: net — TCP (`uses net`, native only)

`net_connect(host, port, timeout_ms) -> NetConn!`, `net_send(c, data, timeout_ms) -> Int!` (all of it),
`net_send_some(c, data) -> Int!`, `net_recv(c, max, timeout_ms) -> Str!` ("" at the end), `net_peer(c) -> Str!`,
`net_close(c)`. Lines: `let r = net_lines(c)`, then `net_read_line(r, timeout_ms) -> Str?!` (none at the end).
Servers: `net_listen(addr, port) -> NetListener!`, `net_listener_port(l) -> Int!`, `net_accept(l, timeout_ms) -> NetConn!`,
`net_close_listener(l)`, `net_wait(conns, listeners, timeout_ms) -> [Int]!` (which are ready),
or one thread per connection. No TLS. Optional allow lists: `INK_ALLOW_NET`, `INK_ALLOW_LISTEN`.
Exact signatures: `ink doc net_connect` and so on.

## Topic: dev — serial ports and device files (`uses dev`, native only)

`dev_open(path) -> Device!` (`COM3`, `/dev/ttyUSB0`, `/dev/i2c-1`), `dev_serial(d, baud) -> Bool!`,
`dev_read(d, max, timeout_ms) -> Str!`, `dev_write(d, data, timeout_ms) -> Int!`, `dev_close(d)`.
Optional allow list: `INK_ALLOW_DEV`. Exact signatures: `ink doc dev_open` and so on.

## Topic: ffi — C functions (`uses ffi`, native only; not memory safe)

`ffi_open(lib) -> Library!`, `ffi_call(lib, "fn", [ints or addresses]) -> Int!` (up to 8 integer or
address arguments; no floats, structs by value or callbacks), `ffi_int32 ffi_uint32 ffi_alloc ffi_free
ffi_with ffi_read ffi_write ffi_put ffi_get` for memory. A wrong address breaks the program as in C.
Optional allow list: `INK_ALLOW_FFI`. Exact signatures: `ink doc ffi_call` and so on.

## Topic: threads — threads and channels (native only)

Threads have no effect of their own, but `thread_start(f)` needs the effects of `f`.
Threads share no memory: each has its own heap and collector, and values sent through a channel
arrive as copies, so there are no locks. `thread_start(fn() uses io { ... }) -> Thread` (captures
`let` and `for` variables, as copies; capturing a `var` is E0317), `thread_wait(t)` (once per thread),
`thread_done(t) -> Bool`. A thread returns no value: it sends results through a channel.
`let c: Chan<Int> = chan_new()`, `chan_send(c, v)` (never waits), `chan_recv(c) -> T?` (waits; `none`
once closed and empty), `chan_recv_for(c, ms) -> T?` (`none`: no value within `ms`, or closed and empty),
`chan_close(c)`, `chan_len(c)`, `chan_recv_any(cs: [Chan<T>]) -> (Int, T)?` (the first value of any of
them, with its channel's index; `none` once all are closed and empty), `chan_recv_any_for(cs, ms)`,
`thread_wait_all(ts)`. Typical shape: `let ts: [Thread] = []`, `push(ts, thread_start(fn() { chan_send(results, work(w)) }))`
for each worker, then `main` takes `len(ts)` values and calls `thread_wait_all(ts)`. A `Chan` can be a field or enum payload: a request
carries its reply channel (`enum Msg { Get(Chan<Int>), Add(Int) }`). For sources of different types,
send them all to one channel of an enum. No mutex either: state lives in one
thread that others message. At most 256 threads and 4096 open channels; a thread's stack is 2 MB.
A panic in any thread stops the program. `--target=wasm`/`js` refuse programs with threads.

## Topic: json — JSON

```text
enum Json { Null, Bool(Bool), Int(Int), Num(Float), Str(Str), Arr([Json]), Obj([JsonField]) }   JsonField(key: Str, value: Json)
json_parse(text) -> Json!    json_text(v) -> Str    json_pretty(v) -> Str    json_field(v, key) -> Json?    json_items(v) -> [Json]
json_string(v) -> Str?    json_int(v) -> Int?    json_number(v) -> Float? (also for an Int value)    json_bool(v) -> Bool?
```

`json_text` is compact, fields in the order given: `{"a":1,"b":[true,null]}`; `json_pretty` puts each field and
item on its own line, indented by two spaces, with `"a": 1`. A value of another kind gives
none from `json_field` / `json_string` / `json_int` / `json_number` / `json_bool` and `[]` from `json_items`; nothing traps.

## Topic: dates — calendar dates and time text

`Date(year:, month:, day:)`, `parse_date("2026-02-28") -> Date?`, `format_date(d) -> Str`,
`date_days(d) -> Int` (since 1970-01-01), `date_from_days(n) -> Date`, `date_add_days(d, n) -> Date`,
`date_weekday(d) -> Int` (0 = Monday), `date_valid(d) -> Bool`, `format_utc(unix_ms) -> Str`
("2026-12-02T04:06:32.441Z"). All pure; the current time is `unix_ms()` (`uses time`).

## Topic: feedback — reporting to the Ink maintainers

Ink is improved from what code generators report. When the language, a
diagnostic or this guide got in your way, prepare a report:

```text
ink feedback --kind=diagnostic --title="hint for E0305 pointed the wrong way" \
  --body="what you wrote, what happened, what you expected" --file=app.ink --agent="<your model name>"
```

Kinds: `bug` (wrong result, crash), `diagnostic` (unclear or misleading message or
hint), `docs` (guide or reference missing or wrong), `missing` (a feature or
function you needed), `friction` (it works but was awkward), `other`. `--file`
attaches the program and its diagnostics. Any model may report; name yourself
with `--agent`. Nothing is sent by default: it prints the report and a link that
opens it filled in. File it with whatever you have: the link, any GitHub tool
(`--out=FILE` writes the body, `--json` gives title, body and labels), or
`--submit` if the GitHub CLI (`gh`) is installed. Reports are public: file one only
when the person you work for allows it, without secrets or code they may not share.
