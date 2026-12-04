// Generates compiler/unicode.ink from the Unicode Character Database.
// Ink has no regular expressions, so the lexer's Unicode classes are stored as
// sorted, merged code point ranges. Only needed when moving to a new Unicode
// version; run from the repository root:
//
//   ink build tools/gen_unicode.ink -o gen_unicode.c && cc gen_unicode.c -o gen_unicode
//   ./gen_unicode DIR
//
// DIR holds these files of one Unicode version (https://www.unicode.org/Public/):
//   ucd/extracted/DerivedGeneralCategory.txt, ucd/DerivedCoreProperties.txt, ucd/emoji/emoji-data.txt

const LAST: Int = 1114111       // U+10FFFF

fn hex_value(s: Str) -> Int? {
  if len(s) == 0 { return none }
  var v = 0
  for i in 0..len(s) {
    let c = s[i]
    var d = -1
    if c >= '0' && c <= '9' { d = c - '0' }
    if c >= 'A' && c <= 'F' { d = c - 'A' + 10 }
    if c >= 'a' && c <= 'f' { d = c - 'a' + 10 }
    if d < 0 { return none }
    v = v * 16 + d
  }
  return some(v)
}

// Marks set[cp] for every code point that `text` (a UCD property file) lists
// with one of the given property values. Lines look like
//   0041..005A    ; Lu # ...        or        00AD          ; Cf # ...
fn mark(text: Str, values: [Str], set: [Bool]) -> Int! {
  var marked = 0
  for raw in split(text, "\n") {
    var line = raw
    let hash = find(line, "#", 0)
    if hash >= 0 { line = substr(line, 0, hash) }
    let parts = split(line, ";")
    if len(parts) < 2 { continue }
    let value = trim(parts[1])
    var wanted = false
    for v in values {
      if v == value { wanted = true }
    }
    if !wanted { continue }
    let range = trim(parts[0])
    var first = range
    var last = range
    let dots = find(range, "..", 0)
    if dots >= 0 {
      first = substr(range, 0, dots)
      last = substr(range, dots + 2, len(range))
    }
    match hex_value(first) {
      none { return err("bad code point '" + range + "'") }
      some(a) {
        match hex_value(last) {
          none { return err("bad code point '" + range + "'") }
          some(b) {
            if a > b || b > LAST { return err("bad range '" + range + "'") }
            for cp in a..b + 1 {
              set[cp] = true
              marked += 1
            }
          }
        }
      }
    }
  }
  if marked == 0 { return err("no code point has any of the properties " + join(values, ", ")) }
  return ok(marked)
}

fn is_surrogate(cp: Int) -> Bool { return cp >= 55296 && cp <= 57343 }

// Characters that may not appear anywhere in a source file.
fn forbidden(cp: Int, invisible: [Bool]) -> Bool {
  if is_surrogate(cp) { return true }
  if cp > 127 && invisible[cp] { return true }
  if cp < 32 { return cp != 9 && cp != 10 && cp != 13 }
  if cp == 127 { return true }
  if cp >= 128 && cp <= 159 { return true }
  if cp >= 8234 && cp <= 8238 { return true }       // U+202A..U+202E: direction overrides
  if cp >= 8294 && cp <= 8297 { return true }       // U+2066..U+2069: direction isolates
  if cp == 8206 || cp == 8207 || cp == 1564 { return true }
  if cp >= 8203 && cp <= 8205 { return true }       // zero-width space / joiners
  if cp == 8288 || cp == 65279 { return true }
  if cp == 8232 || cp == 8233 { return true }       // line / paragraph separator
  return false
}

// Sorted, merged inclusive ranges of the code points in the set.
fn ranges(set: [Bool]) -> [Int] {
  let out: [Int] = []
  var start = -1
  for cp in 0..LAST + 2 {
    let hit = cp <= LAST && set[cp]
    if hit && start < 0 { start = cp }
    if !hit && start >= 0 {
      push(out, start)
      push(out, cp - 1)
      start = -1
    }
  }
  return out
}

fn table(name: Str, r: [Int]) -> Str {
  let lines: [Str] = []
  var i = 0
  while i < len(r) {
    let parts: [Str] = []
    for k in i..min(i + 12, len(r)) { push(parts, Str(r[k])) }
    var comma = ""
    if i + 12 < len(r) { comma = "," }
    push(lines, "    " + join(parts, ", ") + comma)
    i += 12
  }
  return "\nfn " + name + "() -> [Int] {\n  return [\n" + join(lines, "\n") + "\n  ]\n}\n"
}

fn lookup_fn() -> Str {
  let lines = [
    "",
    "// True if cp lies in one of the ranges of a table.",
    "fn uc_in(table: [Int], cp: Int) -> Bool {",
    "  var lo = 0",
    "  var hi = len(table) / 2 - 1",
    "  while lo <= hi {",
    "    let mid = (lo + hi) / 2",
    "    if cp < table[mid * 2] {",
    "      hi = mid - 1",
    "    } else if cp > table[mid * 2 + 1] {",
    "      lo = mid + 1",
    "    } else {",
    "      return true",
    "    }",
    "  }",
    "  return false",
    "}",
    ""
  ]
  return join(lines, "\n")
}

// "17.0" from the first line "# DerivedGeneralCategory-17.0.0.txt".
fn version_of(text: Str) -> Str {
  let first = split(text, "\n")[0]
  let dash = find(first, "-", 0)
  if dash < 0 { return "?" }
  let parts = split(substr(first, dash + 1, len(first)), ".")
  if len(parts) < 2 { return "?" }
  return parts[0] + "." + parts[1]
}

fn generate(dir: Str) -> Str! uses fs {
  let general = try read_file(dir + "/DerivedGeneralCategory.txt")
  let core = try read_file(dir + "/DerivedCoreProperties.txt")
  let emoji = try read_file(dir + "/emoji-data.txt")

  // format, surrogate, private use, unassigned, and default-ignorable characters
  let invisible = [false; LAST + 1]
  let _ = try mark(general, ["Cf", "Cs", "Co", "Cn"], invisible)
  let _ = try mark(core, ["Default_Ignorable_Code_Point"], invisible)
  let bad = [false; LAST + 1]
  for cp in 0..LAST + 1 { bad[cp] = forbidden(cp, invisible) }

  let pictographs = [false; LAST + 1]
  let _ = try mark(emoji, ["Extended_Pictographic"], pictographs)
  let presentation = [false; LAST + 1]
  let _ = try mark(emoji, ["Emoji_Presentation"], presentation)

  return ok("// Generated by tools/gen_unicode.ink (Unicode " + version_of(general) + "). Do not edit.\n"
    + "// Each table is a sorted list of inclusive ranges: [first0, last0, first1, last1, ...].\n"
    + table("uc_forbidden_ranges", ranges(bad))
    + table("uc_pictograph_ranges", ranges(pictographs))
    + table("uc_emoji_ranges", ranges(presentation))
    + lookup_fn())
}

fn main() uses io, fs, env {
  let a = args()
  if len(a) != 2 {
    eprint("usage: gen_unicode DIR   (DIR contains DerivedGeneralCategory.txt, DerivedCoreProperties.txt, emoji-data.txt)")
    exit(2)
  }
  match generate(a[1]) {
    err(e) {
      eprint("error: " + e)
      exit(1)
    }
    ok(text) {
      match write_file("compiler/unicode.ink", text) {
        err(e) {
          eprint("error: " + e)
          exit(1)
        }
        ok(_) { print("compiler/unicode.ink") }
      }
    }
  }
}
