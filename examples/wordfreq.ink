// Word frequency counter: Map, generics, function values and file access.
//
//   ink run examples/wordfreq.ink -- README.md 10        (reads a file: needs fs)
//   ink run examples/wordfreq.ink < file                 (no file argument: reads stdin)

struct Count { word: Str, n: Int }

// Generic merge sort; `less` decides the order.
fn sort<T>(xs: [T], less: fn(T, T) -> Bool) -> [T] {
  if len(xs) < 2 { return xs }
  let mid = len(xs) / 2
  let left: [T] = []
  let right: [T] = []
  for i in 0..len(xs) {
    if i < mid { push(left, xs[i]) } else { push(right, xs[i]) }
  }
  let a = sort(left, less)
  let b = sort(right, less)
  let out: [T] = []
  var i = 0
  var j = 0
  while i < len(a) || j < len(b) {
    if j >= len(b) || (i < len(a) && !less(b[j], a[i])) {
      push(out, a[i])
      i += 1
    } else {
      push(out, b[j])
      j += 1
    }
  }
  return out
}

fn is_letter(c: Int) -> Bool {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 128
}

fn lower(c: Int) -> Int {
  if c >= 'A' && c <= 'Z' { return c + 32 }
  return c
}

fn count_words(text: Str, counts: Map<Int>) {
  let word: [Int] = []
  for i in 0..len(text) + 1 {
    if i < len(text) && is_letter(text[i]) {
      push(word, lower(text[i]))
    } else if len(word) > 0 {
      let w = from_bytes(word)
      map_set(counts, w, (map_get(counts, w) ?? 0) + 1)
      while len(word) > 0 { let _ = pop(word) }
    }
  }
}

fn read_stdin() -> Str uses io {
  let lines: [Str] = []
  while true {
    match read_line() {
      some(line) { push(lines, line) }
      none { return join(lines, "\n") }
    }
  }
}

fn load(argv: [Str]) -> Str! uses io, fs {
  if len(argv) > 1 { return read_file(argv[1]) }
  return ok(read_stdin())
}

fn main() uses io, env, fs {
  let argv = args()
  var top = 10
  if len(argv) > 2 { top = parse_int(argv[2]) ?? 10 }
  match load(argv) {
    err(e) { eprint("error: " + e) }
    ok(text) {
      let counts: Map<Int> = map_new()
      count_words(text, counts)
      let items: [Count] = []
      for w in map_keys(counts) { push(items, Count(word: w, n: map_get(counts, w) ?? 0)) }
      let ranked = sort(items, fn(x: Count, y: Count) -> Bool { return x.n > y.n })
      print(Str(map_len(counts)) + " distinct words")
      for k in 0..min(top, len(ranked)) {
        print(Str(ranked[k].n) + "\t" + ranked[k].word)
      }
    }
  }
}
