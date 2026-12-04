// Compiler driver: loads a program (root file, imports, prelude) and checks it.
import "check_body.ink"
import "prelude_text.ink"
import "native_text.ink"

// File index 0 is the built-in prelude; the root file is index 1.
struct Program {
  files: [Str]
  texts: [Str]
  diags: [Diag]
  var checker: Checker?
}

// Resolves an import path relative to the importing file.
fn resolve_path(from: Str, rel: Str) -> Str {
  let parts: [Str] = []
  for seg in split(from, "/") {
    if seg != "." { push(parts, seg) }
  }
  let _ = pop(parts)
  for seg in split(rel, "/") {
    if seg == "" || seg == "." { continue }
    if seg == ".." {
      if len(parts) > 0 && parts[len(parts) - 1] != ".." {
        let _ = pop(parts)
      } else {
        push(parts, "..")
      }
    } else {
      push(parts, seg)
    }
  }
  return join(parts, "/")
}

fn to_slashes(path: Str) -> Str {
  let b = bytes(path)
  for i in 0..len(b) {
    if b[i] == '\\' { b[i] = '/' }
  }
  return from_bytes(b)
}

fn has_drive(path: Str) -> Bool {
  return len(path) >= 2 && path[1] == ':' && ((path[0] >= 'A' && path[0] <= 'Z') || (path[0] >= 'a' && path[0] <= 'z'))
}

fn mark_prelude(it: Item) {
  match it {
    Item.Fn(d) { d.prelude = true }
    Item.Struct(d) { d.prelude = true }
    Item.Enum(d) { d.prelude = true }
    Item.Const(d) { d.prelude = true }
    Item.Import(_, _, _) { }
  }
}

// The prelude's tokens with its functions `names` renamed to __std_<name>
// (declarations and calls), so that a program can define functions with those
// names while the prelude keeps calling its own.
fn rename_std(toks: [Token], names: [Str], types: [Str]) -> [Token] {
  let out: [Token] = []
  for k in 0..len(toks) {
    let t = toks[k]
    var renamed = false
    if t.t == T_ID && contains(names, t.s) {
      let declared = k > 0 && toks[k - 1].t == T_KW && toks[k - 1].s == "fn"
      let called = k + 1 < len(toks) && toks[k + 1].t == T_OP && toks[k + 1].s == "("
      renamed = declared || called
    }
    // a type name is only ever a type in the prelude: every use is renamed
    if t.t == T_ID && contains(types, t.s) { renamed = true }
    if renamed {
      push(out, Token(t: t.t, s: "__std_" + t.s, n: t.n, big: t.big, line: t.line, col: t.col, nl: t.nl))
    } else {
      push(out, t)
    }
  }
  return out
}

// Every file may choose its own name for a module it imports. Inside the
// compiler a module has one name (the one of the first import seen): this
// rewrites the other names a file uses, in its imports and in `name.x`, to it.
fn unify_aliases(toks: [Token], file: Str, files: [Str], mods: [Str]) -> [Token] {
  let from: [Str] = []
  let to: [Str] = []
  for k in 0..len(toks) {
    if toks[k].t == T_KW && toks[k].s == "import" && k + 3 < len(toks) && toks[k + 1].t == T_STR && toks[k + 2].t == T_ID && toks[k + 2].s == "as" && toks[k + 3].t == T_ID {
      let target = resolve_path(file, toks[k + 1].s)
      for f in 0..len(files) {
        if files[f] == target && len(mods[f]) > 0 && mods[f] != toks[k + 3].s && !contains(from, toks[k + 3].s) {
          push(from, toks[k + 3].s)
          push(to, mods[f])
        }
      }
    }
  }
  if len(from) == 0 { return toks }
  let out: [Token] = []
  for k in 0..len(toks) {
    let t = toks[k]
    var renamed = ""
    if t.t == T_ID {
      let is_alias = k > 0 && toks[k - 1].t == T_ID && toks[k - 1].s == "as" && k > 2 && toks[k - 3].t == T_KW && toks[k - 3].s == "import"
      let is_use = k + 1 < len(toks) && toks[k + 1].t == T_OP && toks[k + 1].s == "." && !(k > 0 && toks[k - 1].t == T_OP && toks[k - 1].s == ".")
      if is_alias || is_use {
        for i in 0..len(from) {
          if from[i] == t.s { renamed = to[i] }
        }
      }
    }
    if len(renamed) > 0 {
      push(out, Token(t: t.t, s: renamed, n: t.n, big: t.big, line: t.line, col: t.col, nl: t.nl))
    } else {
      push(out, t)
    }
  }
  return out
}

// Loads and checks the program whose root file is `root`.
fn load_program(root: Str, root_text: Str) -> Program uses fs { return load_program_with(root, root_text, prelude_text()) }

// The same for the native back end: the prelude followed by its runtime (lib/native.ink).
fn load_program_native(root: Str, root_text: Str) -> Program uses fs {
  return load_program_with(root, root_text, prelude_text() + "\n" + native_text())
}

fn load_program_with(root: Str, root_text: Str, pre: Str) -> Program uses fs {
  let diags: [Diag] = []
  let files = ["<prelude>", to_slashes(root)]
  let texts = [pre, root_text]
  let prog = Program(files: files, texts: texts, diags: diags, checker: none)
  let toks: [[Token]] = []
  let items: [Item] = []
  var pre_items: [Item] = []
  let std_fns: [Str] = []
  let std_types: [Str] = []
  let user_items: [Item] = []
  let mods = ["", ""]             // module name of every file ("" = imported without `as`)

  // the prelude
  match lex(texts[0], diags, 0) {
    err(_) { return prog }
    ok(ptoks) {
      push(toks, ptoks)
      match parse(ptoks, diags, 0, "") {
        err(_) { return prog }
        ok(pitems) {
          for it in pitems {
            mark_prelude(it)
            push(pre_items, it)
            match it {
              Item.Fn(d) { push(std_fns, d.name) }
              Item.Struct(d) { push(std_types, d.name) }
              Item.Enum(d) { push(std_types, d.name) }
              _ { }
            }
          }
        }
      }
    }
  }

  // the root file and, breadth-first, everything it imports (each file once)
  var i = 1
  while i < len(files) {
    let file = files[i]
    let fi = i
    i += 1
    let no_toks: [Token] = []
    match lex(texts[fi], diags, fi) {
      err(_) {
        push(toks, no_toks)
        continue
      }
      ok(lexed) {
        let ftoks = unify_aliases(lexed, file, files, mods)
        push(toks, ftoks)
        match parse(ftoks, diags, fi, mods[fi]) {
          err(_) { continue }
          ok(fitems) {
            for it in fitems {
              match it {
                Item.Import(path, modname, pos) {
                  if !ends_with(path, ".ink") || starts_with(path, "/") || has_drive(path) || find(path, "\\", 0) >= 0 {
                    push(diags, Diag(code: "E0207", msg: "invalid import path '" + path + "'", file: pos.file, line: pos.line, col: pos.col,
                      hint: "imports are relative paths with '/' separators ending in .ink, e.g. import \"lib/util.ink\""))
                    continue
                  }
                  let target = resolve_path(file, path)
                  var known = -1
                  for k in 0..len(files) {
                    if files[k] == target { known = k }
                  }
                  if known >= 0 {
                    if mods[known] != modname {
                      push(diags, Diag(code: "E0207", msg: "file '" + target + "' is imported in two different ways", file: pos.file, line: pos.line, col: pos.col,
                        hint: "a file is imported either always with `as name` (the names may differ) or always without"))
                    }
                    continue
                  }
                  if len(modname) > 0 && contains(mods, modname) {
                    push(diags, Diag(code: "E0207", msg: "module name '" + modname + "' is already used for another file", file: pos.file, line: pos.line, col: pos.col,
                      hint: "choose a different name after `as`"))
                    continue
                  }
                  match read_file(target) {
                    ok(text) {
                      push(files, target)
                      push(texts, text)
                      push(mods, modname)
                    }
                    err(_) {
                      push(diags, Diag(code: "E0207", msg: "cannot find imported file '" + target + "'", file: pos.file, line: pos.line, col: pos.col,
                        hint: "the path is relative to the importing file"))
                    }
                  }
                }
                Item.Fn(d) {
                  if fi > 1 && (d.name == "main" || d.name == mods[fi] + ".main") {
                    push(diags, Diag(code: "E0311", msg: "imported file '" + file + "' defines 'main'; only the root file may", file: d.pos.file,
                      line: d.pos.line, col: d.pos.col, hint: "move shared code into a file without main"))
                  } else {
                    push(user_items, it)
                  }
                }
                _ { push(user_items, it) }
              }
            }
          }
        }
      }
    }
  }
  if len(diags) > 0 { return prog }
  // functions and types of the program that have the name of a standard one replace it
  let shadowed: [Str] = []
  let shadowed_types: [Str] = []
  for it in user_items {
    match it {
      Item.Fn(d) {
        if contains(std_fns, d.name) && !contains(shadowed, d.name) { push(shadowed, d.name) }
      }
      Item.Struct(d) {
        if contains(std_types, d.name) && !contains(shadowed_types, d.name) { push(shadowed_types, d.name) }
      }
      Item.Enum(d) {
        if contains(std_types, d.name) && !contains(shadowed_types, d.name) { push(shadowed_types, d.name) }
      }
      _ { }
    }
  }
  if len(shadowed) > 0 || len(shadowed_types) > 0 {
    let renamed = rename_std(toks[0], shadowed, shadowed_types)
    match parse(renamed, diags, 0, "") {
      err(_) { return prog }
      ok(pitems) {
        toks[0] = renamed
        pre_items = pitems
        for it in pitems { mark_prelude(it) }
      }
    }
  }
  for it in pre_items { push(items, it) }
  for it in user_items { push(items, it) }
  prog.checker = some(check_program(items, toks, 0, diags, mods))
  return prog
}
