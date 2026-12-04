// Parser: tokens -> syntax tree. The first syntax error ends parsing of the file.
import "lexer.ink"
import "ast.ink"

// split: index of a two-character token (`>>`, `>=`, `!=`) whose first character
// has already been consumed as the end of a type, or -1. Tokens are never
// modified, so the same token array can be parsed again.
struct Parser { toks: [Token], var p: Int, diags: [Diag], file: Int, var split: Int, var depth: Int, var chain: Int, var extra: [Stmt], var arm_mode: Int, var arm_target: Str, modname: Str, decls: [Str], var tps: [Str] }

fn cur(ps: Parser) -> Token { return ps.toks[ps.p] }
fn peek_at(ps: Parser, k: Int) -> Token { return ps.toks[min(ps.p + k, len(ps.toks) - 1)] }
fn tok_pos(ps: Parser, t: Token) -> Pos { return Pos(line: t.line, col: t.col, file: ps.file) }
fn cur_pos(ps: Parser) -> Pos {
  let t = cur(ps)
  // the second half of a split two-character token starts one column later
  if ps.split == ps.p { return Pos(line: t.line, col: t.col + 1, file: ps.file) }
  return tok_pos(ps, t)
}

// Text of the current token for error messages (the remaining half of a split token).
fn show_cur(ps: Parser) -> Str {
  let t = cur(ps)
  if ps.split == ps.p && t.t == T_OP && len(t.s) == 2 { return "'" + substr(t.s, 1, 2) + "'" }
  return show(t)
}
fn prev_pos(ps: Parser) -> Pos { return tok_pos(ps, ps.toks[ps.p - 1]) }

// Text of a token for error messages.
fn show(t: Token) -> Str {
  if t.t == T_EOF { return "end of file" }
  if t.t == T_STR { return "string literal" }
  if t.t == T_INT {
    if t.big { return "'9223372036854775808'" }
    return "'" + Str(t.n) + "'"
  }
  return "'" + t.s + "'"
}

fn perr<T>(ps: Parser, msg: Str, hint: Str) -> T! {
  var h = hint
  if len(h) == 0 { h = foreign_hint(ps) }
  return fail(ps.diags, "E0100", msg, cur_pos(ps), h)
}

// A hint for syntax of other languages at the current token ("" if it is none of them).
fn foreign_hint(ps: Parser) -> Str {
  let t = cur(ps)
  let next = peek_at(ps, 1)
  var before = t
  var before2 = t
  if ps.p > 0 { before = ps.toks[ps.p - 1] }
  if ps.p > 1 { before2 = ps.toks[ps.p - 2] }
  if t.t == T_OP && t.s == "+" && ps.p > 0 && before.t == T_OP && before.s == "+" { return "there is no `++`: write `x += 1`" }
  if ps.p > 1 && before.t == T_OP && before.s == "-" && before2.t == T_OP && before2.s == "-" { return "there is no `--`: write `x -= 1`" }
  if ps.p > 1 && before.t == T_OP && before.s == "+" && before2.t == T_OP && before2.s == "+" { return "there is no `++`: write `x += 1` as its own statement" }
  if t.t == T_OP && t.s == "!" && ps.p > 0 && (before.t == T_ID || (before.t == T_OP && (before.s == ")" || before.s == "]"))) {
    return "there is no postfix `!`: write `unwrap(x)` to stop on none / an error, or `try x` to pass an error on"
  }
  if ps.p > 1 && before.t == T_OP && before.s == "!" && (before2.t == T_ID || (before2.t == T_OP && (before2.s == ")" || before2.s == "]"))) {
    return "there is no postfix `!`: write `unwrap(x)` to stop on none / an error, or `try x` to pass an error on"
  }
  if t.t == T_OP && t.s == "?" && ps.p > 0 && (next.t != T_ID && next.t != T_INT && next.t != T_FLOAT && next.t != T_STR) && !(next.t == T_OP && (next.s == "(" || next.s == "-")) {
    return "there is no postfix `?`: write `try x` to pass an error on to the caller"
  }
  if t.t == T_OP && t.s == "?" {
    return "a conditional is written `cond ? a : b`; there is no postfix `?`: write `try x` to pass an error on to the caller"
  }
  if t.t == T_OP && (t.s == "=>" || (t.s == "=" && next.t == T_OP && (next.s == ">" || next.s == ">="))) {
    return "there are no arrow functions: write `fn(x: Int) -> Int { return x + 1 }`"
  }
  if t.t == T_OP && t.s == "(" && ps.p > 0 && before.t == T_KW && before.s == "for" {
    return "there is no C-style `for`: write `for i in 0..n { ... }`, or `var i = 0` and `while i < n { ... i += 1 }`"
  }
  if ps.p > 0 && before.t == T_OP && before.s == ")" && (before2.t == T_OP || before2.t == T_ID || before2.t == T_INT) && t.t != T_OP {
    return "a block needs braces: `if cond { ... }`, `while cond { ... }`"
  }
  return ""
}

fn is_op(ps: Parser, v: Str) -> Bool { return cur(ps).t == T_OP && cur(ps).s == v }
fn is_kw(ps: Parser, v: Str) -> Bool { return cur(ps).t == T_KW && cur(ps).s == v }

fn eat_op(ps: Parser, v: Str) -> Bool {
  if is_op(ps, v) {
    ps.p += 1
    return true
  }
  return false
}

fn eat_kw(ps: Parser, v: Str) -> Bool {
  if is_kw(ps, v) {
    ps.p += 1
    return true
  }
  return false
}

// Consumes operator v or reports "expected 'v' <ctx>".
fn need(ps: Parser, v: Str, ctx: Str) -> Bool! {
  if eat_op(ps, v) { return ok(true) }
  if v == "=" && ps.split == ps.p && (is_op(ps, ">=") || is_op(ps, "!=")) {
    // the `=` that was glued to the end of a type, as in `let x: Box<Int>= ...`
    ps.p += 1
    ps.split = -1
    return ok(true)
  }
  var c = ""
  if len(ctx) > 0 { c = " " + ctx }
  return perr(ps, "expected '" + v + "'" + c + ", found " + show_cur(ps), "")
}

fn need_kw(ps: Parser, v: Str) -> Bool! {
  if eat_kw(ps, v) { return ok(true) }
  return perr(ps, "expected '" + v + "', found " + show_cur(ps), "")
}

fn ident(ps: Parser, what: Str) -> Str! {
  let t = cur(ps)
  if t.t != T_ID {
    var hint = ""
    if t.t == T_KW { hint = "'" + t.s + "' is a reserved keyword and cannot be used as a name" }
    return perr(ps, "expected " + what + ", found " + show(t), hint)
  }
  ps.p += 1
  return ok(t.s)
}

fn parse_effects(ps: Parser) -> [EffectRef]! {
  let effects: [EffectRef] = []
  if eat_kw(ps, "uses") {
    while true {
      let name = try ident(ps, "effect name")
      push(effects, EffectRef(name: name, pos: prev_pos(ps)))
      if !eat_op(ps, ",") { break }
    }
  }
  return ok(effects)
}

// Bounded nesting: the parser, the checker and the back ends all recurse over the tree.
fn parse_type(ps: Parser) -> TypeNode! {
  if ps.depth >= 256 { return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels)", cur_pos(ps), "split deeply nested expressions or blocks into separate functions") }
  ps.depth += 1
  let r = parse_type1(ps)
  ps.depth -= 1
  return r
}

fn parse_type1(ps: Parser) -> TypeNode! {
  let at = cur_pos(ps)
  var ty = TypeNode.Name("", [], at)
  if eat_op(ps, "[") {
    let elem = try parse_type(ps)
    let _ = try need(ps, "]", "to close array type")
    ty = TypeNode.Array(elem, at)
  } else if eat_op(ps, "(") {
    ty = try parse_type(ps)
    if is_op(ps, ",") {
      // a tuple type `(A, B)` is the standard struct Tuple2<A, B> (up to four parts)
      let parts = [ty]
      while eat_op(ps, ",") {
        if is_op(ps, ")") { break }
        push(parts, try parse_type(ps))
      }
      if len(parts) > 4 { return perr(ps, "a tuple has at most 4 parts", "use a struct with named fields") }
      if len(parts) < 2 { return perr(ps, "a tuple has at least 2 parts", "for one value leave out the comma: `(T)` is T") }
      ty = TypeNode.Name("tuple@" + Str(len(parts)), parts, at)
    }
    let _ = try need(ps, ")", "to close parenthesized type")
  } else if eat_kw(ps, "fn") {
    let _ = try need(ps, "(", "after 'fn' in a function type")
    let params: [TypeNode] = []
    while !eat_op(ps, ")") {
      push(params, try parse_type(ps))
      if !is_op(ps, ")") { let _ = try need(ps, ",", "between parameter types") }
    }
    var ret: TypeNode? = none
    if eat_op(ps, "->") { ret = some(try parse_type(ps)) }
    let effects = try parse_effects(ps)
    return ok(TypeNode.Fn(params, ret, effects, at))
  } else {
    var name = try ident(ps, "type name")
    if is_op(ps, ".") && peek_at(ps, 1).t == T_ID {
      // a type of another module: m.Name
      ps.p += 1
      name = name + "." + (try ident(ps, "type name"))
    } else {
      name = qual(ps, name)
    }
    let targs: [TypeNode] = []
    if is_op(ps, "<") {
      ps.p += 1
      while true {
        push(targs, try parse_type(ps))
        if eat_op(ps, ",") { continue }
        // `>>` and `>=` may be glued to the closing `>` of nested type arguments
        if is_op(ps, ">>") {
          if ps.split == ps.p {
            ps.p += 1          // second half: closes this list
            ps.split = -1
          } else {
            ps.split = ps.p    // first half: closes this list, the token stays for the outer one
          }
          break
        }
        if is_op(ps, ">=") {
          ps.split = ps.p
          break
        }
        let _ = try need(ps, ">", "to close type arguments")
        break
      }
    }
    ty = TypeNode.Name(name, targs, at)
  }
  var suffixes = 0
  while true {
    suffixes += 1
    if suffixes > 16 {
      return fail(ps.diags, "E0101", "a type with more than 16 `?` / `!` in a row", cur_pos(ps), "`T??` does not exist and `T!!` has no use: write `T?`, `T!` or `T?!`")
    }
    if is_op(ps, "?") {
      ps.p += 1
      ty = TypeNode.Opt(ty, at)
    } else if is_op(ps, "??") {
      ps.p += 1
      ty = TypeNode.Opt(TypeNode.Opt(ty, at), at)
    } else if is_op(ps, "!") {
      ps.p += 1
      ty = TypeNode.Res(ty, at)
    } else if is_op(ps, "!=") && ps.split != ps.p {
      // `let x: Int!= ...`: the `!` ends the type, the `=` is left for the statement
      ps.split = ps.p
      ty = TypeNode.Res(ty, at)
      break
    } else {
      break
    }
  }
  return ok(ty)
}

fn parse_type_params(ps: Parser) -> [Str]! {
  let tparams: [Str] = []
  if !eat_op(ps, "<") { return ok(tparams) }
  while true {
    push(tparams, try ident(ps, "type parameter name"))
    if !eat_op(ps, ",") { break }
  }
  let _ = try need(ps, ">", "to close type parameters")
  return ok(tparams)
}

fn parse_block(ps: Parser) -> [Stmt]! {
  let _ = try need(ps, "{", "to start a block")
  let stmts: [Stmt] = []
  while !is_op(ps, "}") {
    if cur(ps).t == T_EOF { return perr(ps, "expected '}' to close block, found end of file", "") }
    if eat_op(ps, ";") { continue }
    push(stmts, try parse_stmt(ps))
    // statements a form adds after itself (`let x = match ...` is a declaration and a match)
    while len(ps.extra) > 0 { push(stmts, remove_at(ps.extra, 0)) }
  }
  ps.p += 1
  return ok(stmts)
}

fn is_assign_op(t: Token) -> Bool {
  return t.t == T_OP && (t.s == "=" || t.s == "+=" || t.s == "-=" || t.s == "*=" || t.s == "/=" || t.s == "%=")
}

// Bounded nesting: the parser, the checker and the back ends all recurse over the tree.
fn parse_stmt(ps: Parser) -> Stmt! {
  if ps.depth >= 256 { return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels)", cur_pos(ps), "split deeply nested expressions or blocks into separate functions") }
  ps.depth += 1
  let r = parse_stmt1(ps)
  ps.depth -= 1
  return r
}

fn parse_stmt1(ps: Parser) -> Stmt! {
  let t = cur(ps)
  let at = cur_pos(ps)
  if t.t == T_KW {
    if (t.s == "let" || t.s == "var") && peek_at(ps, 1).t == T_OP && peek_at(ps, 1).s == "(" {
      // `let (a, b) = value`: the value once, then each name from its part
      ps.p += 2
      let names: [Str] = []
      while !eat_op(ps, ")") {
        push(names, try ident(ps, "variable name"))
        if !is_op(ps, ")") { let _ = try need(ps, ",", "between the names of `let (a, b) = ...`") }
      }
      if len(names) < 2 || len(names) > 4 { return perr(ps, "`let (a, b) = ...` takes 2 to 4 names", "") }
      let _ = try need(ps, "=", "after `let (...)`")
      let init = try parse_expr(ps, 1)
      let tmp = "tuple@" + Str(at.line) + ":" + Str(at.col) // not a name a program can write
      for i, nm in names {
        let part = mk_expr(ExprKind.Field(mk_expr(ExprKind.Ident(tmp), at), "_" + Str(i)), at)
        push(ps.extra, mk_stmt(StmtKind.Let(t.s == "var", nm, none, part), at))
      }
      let whole = mk_stmt(StmtKind.Let(false, tmp, none, init), at)
      whole.ename = "tuple " + Str(len(names))
      return ok(whole)
    }
    if t.s == "let" || t.s == "var" {
      ps.p += 1
      let name = try ident(ps, "variable name")
      var ty: TypeNode? = none
      if eat_op(ps, ":") { ty = some(try parse_type(ps)) }
      let _ = try need(ps, "=", "after variable name (every variable must be initialized)")
      if is_kw(ps, "match") && name != "_" {
        // `let x = match v { P { a } Q { b } }`: x is declared, and each arm ends by giving it its value
        ps.arm_mode = 1
        ps.arm_target = name
        push(ps.extra, try parse_match(ps))
        let done = mk_expr(ExprKind.Ident("match@done:" + name), at)
        done.internal = true
        push(ps.extra, mk_stmt(StmtKind.ExprStmt(done), at))
        let marker = mk_expr(ExprKind.Ident("match@value"), at)
        marker.internal = true
        return ok(mk_stmt(StmtKind.Let(t.s == "var", name, ty, marker), at))
      }
      let init = try parse_expr(ps, 1)
      return ok(mk_stmt(StmtKind.Let(t.s == "var", name, ty, init), at))
    }
    if t.s == "if" { return parse_if(ps) }
    if t.s == "while" && peek_at(ps, 1).t == T_KW && peek_at(ps, 1).s == "let" {
      // `while let PATTERN = value { body }` is `while true { match value { PATTERN { body } _ { break } } }`
      ps.p += 2
      let pat = try parse_pattern(ps)
      let _ = try need(ps, "=", "after the pattern of `while let`")
      let subject = try parse_expr(ps, 1)
      let inner = try parse_block(ps)
      let stop_locals: [Int] = []
      let go_locals: [Int] = []
      let arms = [Arm(pat: pat, body: inner, tag: -1, locals: go_locals), Arm(pat: Pattern.Wild(at), body: [mk_stmt(StmtKind.Break, at)], tag: -1, locals: stop_locals)]
      return ok(mk_stmt(StmtKind.While(mk_expr(ExprKind.BoolLit(true), at), [named_stmt(mk_stmt(StmtKind.Match(subject, arms), at), "while let")]), at))
    }
    if t.s == "while" {
      ps.p += 1
      let cond = try parse_expr(ps, 1)
      let body = try parse_block(ps)
      return ok(mk_stmt(StmtKind.While(cond, body), at))
    }
    if t.s == "for" {
      ps.p += 1
      let name = try ident(ps, "loop variable name")
      if eat_op(ps, ",") {
        // `for i, x in xs { body }` is `var i = -1` and `for x in xs { i += 1  body }` in a block of their own
        let item = try ident(ps, "name for the element (`for i, x in xs`)")
        let _ = try need_kw(ps, "in")
        let iter = try parse_expr(ps, 1)
        if is_op(ps, "..") { return perr(ps, "`for i, x in` needs an array, not a range", "count with `for i in a..b`") }
        let inner = try parse_block(ps)
        let counter = "idx@" + Str(at.line) + ":" + Str(at.col) // not a name a program can write
        let body2 = [
          mk_stmt(StmtKind.Assign("+=", mk_expr(ExprKind.Ident(counter), at), mk_expr(ExprKind.IntLit(1), at)), at),
          mk_stmt(StmtKind.Let(false, name, none, mk_expr(ExprKind.Ident(counter), at)), at),
        ]
        for st in inner { push(body2, st) }
        let block = [
          mk_stmt(StmtKind.Let(true, counter, none, mk_expr(ExprKind.IntLit(-1), at)), at),
          pair_loop(mk_stmt(StmtKind.ForIn(item, iter, body2), at)),
        ]
        return ok(mk_stmt(StmtKind.If(mk_expr(ExprKind.BoolLit(true), at), block, none), at))
      }
      let _ = try need_kw(ps, "in")
      let from = try parse_expr(ps, 1)
      if eat_op(ps, "..") {
        let to = try parse_expr(ps, 1)
        let body = try parse_block(ps)
        return ok(mk_stmt(StmtKind.For(name, from, to, body), at))
      }
      let body = try parse_block(ps)
      return ok(mk_stmt(StmtKind.ForIn(name, from, body), at))
    }
    if t.s == "return" && peek_at(ps, 1).t == T_KW && peek_at(ps, 1).s == "match" && !peek_at(ps, 1).nl {
      // `return match v { P { a } ... }`: each arm returns its value
      ps.p += 1
      ps.arm_mode = 2
      return parse_match(ps)
    }
    if t.s == "return" {
      ps.p += 1
      var value: Expr? = none
      if !cur(ps).nl && !is_op(ps, "}") && !is_op(ps, ";") && cur(ps).t != T_EOF { value = some(try parse_expr(ps, 1)) }
      return ok(mk_stmt(StmtKind.Return(value), at))
    }
    if t.s == "break" {
      ps.p += 1
      return ok(mk_stmt(StmtKind.Break, at))
    }
    if t.s == "continue" {
      ps.p += 1
      return ok(mk_stmt(StmtKind.Continue, at))
    }
    if t.s == "match" { return parse_match(ps) }
    if t.s == "fn" || t.s == "struct" || t.s == "enum" || t.s == "const" || t.s == "pub" || t.s == "import" {
      return perr(ps, "'" + t.s + "' declarations are only allowed at the top level of a file", "")
    }
  }
  if cur(ps).t == T_ID && peek_at(ps, 1).t == T_OP && peek_at(ps, 1).s == "=" && peek_at(ps, 2).t == T_KW && peek_at(ps, 2).s == "match" {
    // `x = match v { ... }`: each arm assigns its value to x
    ps.arm_target = cur(ps).s
    ps.p += 2
    ps.arm_mode = 3
    return parse_match(ps)
  }
  let e = try parse_expr(ps, 1)
  if is_assign_op(cur(ps)) {
    let op = cur(ps).s
    var valid = false
    match e.kind {
      ExprKind.Ident(_) { valid = true }
      ExprKind.Index(_, _) { valid = true }
      ExprKind.Field(_, _) { valid = true }
      _ { }
    }
    if !valid {
      return perr(ps, "invalid assignment target", "only variables, array elements `a[i]` and struct fields `s.f` can be assigned")
    }
    ps.p += 1
    let value = try parse_expr(ps, 1)
    return ok(mk_stmt(StmtKind.Assign(op, e, value), at))
  }
  return ok(mk_stmt(StmtKind.ExprStmt(e), at))
}

// Bounded nesting: the parser, the checker and the back ends all recurse over the tree.
fn parse_if(ps: Parser) -> Stmt! {
  if ps.depth >= 256 { return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels)", cur_pos(ps), "split deeply nested expressions or blocks into separate functions") }
  ps.depth += 1
  let r = parse_if1(ps)
  ps.depth -= 1
  return r
}

fn parse_if1(ps: Parser) -> Stmt! {
  let at = cur_pos(ps)
  let _ = try need_kw(ps, "if")
  if is_kw(ps, "let") {
    // `if let PATTERN = value { A } else { B }` is `match value { PATTERN { A } _ { B } }`
    ps.p += 1
    let pat = try parse_pattern(ps)
    let _ = try need(ps, "=", "after the pattern of `if let`")
    let subject = try parse_expr(ps, 1)
    let yes = try parse_block(ps)
    var no: [Stmt] = []
    if eat_kw(ps, "else") {
      if is_kw(ps, "if") {
        no = [try parse_if(ps)]
      } else {
        no = try parse_block(ps)
      }
    }
    let no_locals: [Int] = []
    let yes_locals: [Int] = []
    let arms = [Arm(pat: pat, body: yes, tag: -1, locals: yes_locals), Arm(pat: Pattern.Wild(at), body: no, tag: -1, locals: no_locals)]
    return ok(named_stmt(mk_stmt(StmtKind.Match(subject, arms), at), "if let"))
  }
  let cond = try parse_expr(ps, 1)
  let then = try parse_block(ps)
  var els: [Stmt]? = none
  if eat_kw(ps, "else") {
    if is_kw(ps, "if") {
      els = some([try parse_if(ps)])
    } else {
      els = some(try parse_block(ps))
    }
  }
  return ok(mk_stmt(StmtKind.If(cond, then, els), at))
}

fn parse_match(ps: Parser) -> Stmt! {
  let at = cur_pos(ps)
  // a match used as a value: how each arm passes its value on (0 = an ordinary match)
  let mode = ps.arm_mode
  let target = ps.arm_target
  ps.arm_mode = 0
  let _ = try need_kw(ps, "match")
  let subject = try parse_expr(ps, 1)
  let _ = try need(ps, "{", "to start match arms")
  let c0 = cur(ps)
  let c1 = peek_at(ps, 1)
  // a bare name before `{` or `|` is a constant: patterns of enums are always `Enum.Variant`
  let const_arm = c0.t == T_ID && c0.s != "_" && c1.t == T_OP && (c1.s == "{" || c1.s == "|")
  if const_arm || c0.t == T_STR || c0.t == T_INT || c0.t == T_FLOAT || (c0.t == T_OP && c0.s == "-") || (c0.t == T_KW && (c0.s == "true" || c0.s == "false")) {
    return parse_value_match(ps, subject, at, mode, target)
  }
  let arms: [Arm] = []
  while !eat_op(ps, "}") {
    if eat_op(ps, ",") || eat_op(ps, ";") { continue }
    let pat = try parse_pattern(ps)
    let body = try finish_arm(ps, try parse_block(ps), mode, target, at)
    let locals: [Int] = []
    push(arms, Arm(pat: pat, body: body, tag: -1, locals: locals))
  }
  return ok(mk_stmt(StmtKind.Match(subject, arms), at))
}

// A match on values: `match s { "a" { ... } "b" | "c" { ... } _ { ... } }`.
// It becomes `let t = s` and a chain of `if t == "a" { ... } else if ...` in a block of their own,
// so the subject is evaluated once and every back end has it.
// The arm of a match used as a value ends with that value: it becomes `return value`
// (mode 2) or `target = value` (modes 1 and 3). An arm may also end by leaving
// (`return`, `break`, `continue`, or a call such as panic that never returns).
fn finish_arm(ps: Parser, body: [Stmt], mode: Int, target: Str, at: Pos) -> [Stmt]! {
  if mode == 0 { return ok(body) }
  if len(body) == 0 {
    return fail(ps.diags, "E0100", "an arm of a match used as a value has no value", prev_pos(ps), "end the arm with its value: `P { value }`")
  }
  let last = body[len(body) - 1]
  match last.kind {
    StmtKind.ExprStmt(v) {
      if mode == 2 {
        body[len(body) - 1] = mk_stmt(StmtKind.Return(some(v)), last.pos)
      } else {
        let give = mk_stmt(StmtKind.Assign("=", mk_expr(ExprKind.Ident(target), v.pos), v), last.pos)
        if mode == 1 { give.ename = "match value" }
        body[len(body) - 1] = give
      }
      return ok(body)
    }
    StmtKind.Return(_) { return ok(body) }
    StmtKind.Break { return ok(body) }
    StmtKind.Continue { return ok(body) }
    _ { }
  }
  return fail(ps.diags, "E0100", "an arm of a match used as a value must end with its value", last.pos,
    "make the value the last line of the arm (`P { let y = f(x)  y * 2 }`); for a choice inside an arm write `c ? a : b`")
}

fn parse_value_match(ps: Parser, subject: Expr, at: Pos, mode: Int, target: Str) -> Stmt! {
  let tmp = "match@" + Str(at.line) + ":" + Str(at.col) // not a name a program can write
  let conds: [Expr] = []
  let bodies: [[Stmt]] = []
  var rest: [Stmt]? = none
  while !eat_op(ps, "}") {
    if eat_op(ps, ",") || eat_op(ps, ";") { continue }
    if cur(ps).t == T_EOF { return perr(ps, "expected '}' to close match, found end of file", "") }
    if cur(ps).t == T_ID && cur(ps).s == "_" {
      ps.p += 1
      ps.depth += len(conds)
      let rest_block = parse_block(ps)
      ps.depth -= len(conds)
      rest = some(try finish_arm(ps, try rest_block, mode, target, at))
      while eat_op(ps, ",") || eat_op(ps, ";") { }
      if !is_op(ps, "}") { return perr(ps, "the `_` arm must be the last arm of a match", "move it to the end") }
      continue
    }
    // one or more values separated by `|`; each is an expression that binds tighter than `|`
    let vat = cur_pos(ps)
    var cond = mk_expr(ExprKind.Binary("==", mk_expr(ExprKind.Ident(tmp), vat), try parse_expr(ps, 6)), vat)
    while eat_op(ps, "|") {
      let nat = cur_pos(ps)
      let next = mk_expr(ExprKind.Binary("==", mk_expr(ExprKind.Ident(tmp), nat), try parse_expr(ps, 6)), nat)
      cond = mk_expr(ExprKind.Binary("||", cond, next), nat)
    }
    push(conds, cond)
    if ps.depth + len(conds) >= 256 {
      return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels): each arm of a match on values counts as one level", vat,
        "look the value up in a Map (`{\"key\": value, ...}`) or split the match into several functions")
    }
    // this arm's block sits that deep in the chain of ifs the match becomes
    ps.depth += len(conds)
    let arm_block = parse_block(ps)
    ps.depth -= len(conds)
    push(bodies, try finish_arm(ps, try arm_block, mode, target, at))
  }
  match rest {
    none {
      ps.p -= 1
      return perr(ps, "a match on values needs a final `_ { ... }` arm", "add `_ { }` for every other value (it may be empty)")
    }
    some(_) { }
  }
  if ps.depth + len(conds) >= 256 {
    return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels): this match on values has " + Str(len(conds)) + " arms", at,
      "each arm of a match on values counts as one level; look the value up in a Map (`{\"key\": value, ...}`) or split the match into several functions")
  }
  var chain = rest
  var i = len(conds) - 1
  while i >= 0 {
    chain = some([mk_stmt(StmtKind.If(conds[i], bodies[i], chain), conds[i].pos)])
    i -= 1
  }
  let block = [mk_stmt(StmtKind.Let(false, tmp, none, subject), at)]
  for st in chain ?? [] { push(block, st) }
  return ok(mk_stmt(StmtKind.If(mk_expr(ExprKind.BoolLit(true), at), block, none), at))
}

fn parse_pattern(ps: Parser) -> Pattern! {
  let at = cur_pos(ps)
  if eat_kw(ps, "none") { return ok(Pattern.NoneP(at)) }
  if eat_kw(ps, "some") {
    let _ = try need(ps, "(", "after 'some' in pattern")
    let bind = try ident(ps, "binding name")
    let _ = try need(ps, ")", "")
    return ok(Pattern.SomeP(bind, at))
  }
  let first = try ident(ps, "pattern")
  if first == "_" { return ok(Pattern.Wild(at)) }
  if (first == "ok" || first == "err") && is_op(ps, "(") {
    ps.p += 1
    let bind = try ident(ps, "binding name")
    let _ = try need(ps, ")", "")
    if first == "ok" { return ok(Pattern.OkP(bind, at)) }
    return ok(Pattern.ErrP(bind, at))
  }
  if !eat_op(ps, ".") {
    return perr(ps, "expected '.' in pattern", "enum patterns are written 'EnumName.Variant' or 'EnumName.Variant(a, b)'; other patterns: some(x), none, ok(x), err(e), _. A match on values must begin with a literal or a plain constant name: put such an arm first, or use if / else if")
  }
  var ename = qual(ps, first)
  var variant = try ident(ps, "variant name")
  if is_op(ps, ".") {
    // an enum of another module: m.Enum.Variant
    ps.p += 1
    ename = first + "." + variant
    variant = try ident(ps, "variant name")
  }
  let binds: [Bind] = []
  if is_op(ps, "(") && !cur(ps).nl {
    ps.p += 1
    while !eat_op(ps, ")") {
      let name = try ident(ps, "binding name")
      push(binds, Bind(name: name, pos: prev_pos(ps)))
      if !is_op(ps, ")") { let _ = try need(ps, ",", "between pattern bindings") }
    }
  }
  return ok(Pattern.Variant(ename, variant, binds, at))
}

// Binary operator precedence (higher binds tighter); 0 if op is not a binary
// operator. Bitwise operators bind tighter than comparisons (unlike C).
fn prec(op: Str) -> Int {
  // `??` binds tightest of the binary operators: `x ?? d == y` is `(x ?? d) == y`
  if op == "??" { return 11 }
  if op == "||" { return 2 }
  if op == "&&" { return 3 }
  if op == "==" || op == "!=" || op == "<" || op == "<=" || op == ">" || op == ">=" { return 4 }
  if op == "|" { return 5 }
  if op == "^" { return 6 }
  if op == "&" { return 7 }
  if op == "<<" || op == ">>" { return 8 }
  if op == "+" || op == "-" || op == "+%" || op == "-%" { return 9 }
  if op == "*" || op == "/" || op == "%" || op == "*%" { return 10 }
  return 0
}

fn parse_expr(ps: Parser, min_prec: Int) -> Expr! {
  if ps.chain >= 1000 {
    return fail(ps.diags, "E0101", "code is nested too deeply (an expression of more than 1000 chained parts)", cur_pos(ps), "split the expression into several statements")
  }
  ps.chain += 1
  let r = parse_expr_chain(ps, min_prec)
  ps.chain -= 1
  return r
}

fn parse_expr_chain(ps: Parser, min_prec: Int) -> Expr! {
  var left = try parse_unary(ps)
  while true {
    let t = cur(ps)
    if t.t != T_OP { break }
    let pr = prec(t.s)
    if pr == 0 || pr < min_prec { break }
    ps.p += 1
    // `??` is right-associative; everything else is left-associative.
    var next_min = pr + 1
    if t.s == "??" { next_min = pr }
    let right = try parse_expr(ps, next_min)
    left = mk_expr(ExprKind.Binary(t.s, left, right), tok_pos(ps, t))
    if pr == 4 && cur(ps).t == T_OP && prec(cur(ps).s) == 4 {
      let tb = ps.toks[max(ps.p - 1, 0)]
      if is_op(ps, ">") && tb.t == T_ID && len(tb.s) > 0 && tb.s[0] >= 'A' && tb.s[0] <= 'Z' && peek_at(ps, 1).t == T_OP && peek_at(ps, 1).s == "(" {
        return perr(ps, "type arguments are never written at a call", "leave out `<" + tb.s + ">`: the type is inferred from the arguments, `f(x)`")
      }
      return perr(ps, "comparison operators cannot be chained", "write `a < b && b < c` instead of `a < b < c`; if this was a call with type arguments, leave them out: `f(x)`, not `f<T>(x)` (they are inferred)")
    }
  }
  // `cond ? a : b` binds loosest and is right-associative. It is kept as
  // Binary("?:", cond, Binary(":", a, b)).
  if min_prec <= 1 && is_op(ps, "?") && starts_expr(peek_at(ps, 1)) {
    let qt = cur(ps)
    ps.p += 1
    let a = try parse_expr(ps, 1)
    if !is_op(ps, ":") {
      return perr(ps, "expected ':' of the conditional `cond ? a : b`, found " + show_cur(ps),
        "a conditional is written `cond ? a : b`; there is no postfix `?`: write `try x` to pass an error on to the caller")
    }
    ps.p += 1
    let b = try parse_expr(ps, 1)
    let at = tok_pos(ps, qt)
    left = mk_expr(ExprKind.Binary("?:", left, mk_expr(ExprKind.Binary(":", a, b), at)), at)
  }
  return ok(left)
}

// Marks a statement the parser wrote for another form, so that messages can name that form.
fn named_stmt(s: Stmt, form: Str) -> Stmt {
  s.ename = form
  return s
}

fn pair_loop(s: Stmt) -> Stmt {
  s.ename = "pair"
  return s
}

fn all_digits(s: Str) -> Bool {
  for c in bytes(s) {
    if c < '0' || c > '9' { return false }
  }
  return true
}

// "0.1": two small whole numbers with a dot, as the lexer reads `t.0.1`.
fn is_index_pair(text: Str) -> Bool {
  let dot = find(text, ".", 0)
  if dot <= 0 || dot >= len(text) - 1 || dot > 1 || len(text) - dot - 1 > 1 { return false }
  for i, c in bytes(text) {
    if i != dot && (c < '0' || c > '9') { return false }
  }
  return true
}

// Whether a token can begin an expression (decides between `c ? a : b` and a stray `?`).
fn starts_expr(t: Token) -> Bool {
  if t.t == T_INT || t.t == T_FLOAT || t.t == T_STR || t.t == T_ID { return true }
  if t.t == T_KW { return t.s == "true" || t.s == "false" || t.s == "none" || t.s == "some" || t.s == "try" || t.s == "fn" }
  if t.t == T_OP { return t.s == "(" || t.s == "[" || t.s == "{" || t.s == "-" || t.s == "!" }
  return false
}

// Bounded nesting: the parser, the checker and the back ends all recurse over the tree.
fn parse_unary(ps: Parser) -> Expr! {
  if ps.depth >= 256 { return fail(ps.diags, "E0101", "code is nested too deeply (more than 256 levels)", cur_pos(ps), "split deeply nested expressions or blocks into separate functions") }
  ps.depth += 1
  let r = parse_unary1(ps)
  ps.depth -= 1
  return r
}

fn parse_unary1(ps: Parser) -> Expr! {
  let t = cur(ps)
  if t.t == T_OP && (t.s == "-" || t.s == "!") {
    ps.p += 1
    if t.s == "-" && cur(ps).t == T_INT && !(peek_at(ps, 1).t == T_OP && peek_at(ps, 1).s == ".") {
      let lit = cur(ps)
      ps.p += 1
      var v = lit.n
      if !lit.big { v = 0 - lit.n }
      return parse_postfix(ps, mk_expr(ExprKind.IntLit(v), tok_pos(ps, t)))
    }
    let e = try parse_unary(ps)
    return ok(mk_expr(ExprKind.Unary(t.s, e), tok_pos(ps, t)))
  }
  if t.t == T_KW && t.s == "try" {
    ps.p += 1
    let e = try parse_unary(ps)
    return ok(mk_expr(ExprKind.Try(e), tok_pos(ps, t)))
  }
  let prim = try parse_primary(ps)
  return parse_postfix(ps, prim)
}

fn parse_args(ps: Parser) -> [Arg]! {
  let args0: [Arg] = []
  while !eat_op(ps, ")") {
    var name = ""
    if cur(ps).t == T_ID && peek_at(ps, 1).t == T_OP && peek_at(ps, 1).s == ":" {
      name = cur(ps).s
      ps.p += 2
    }
    let value = try parse_expr(ps, 1)
    push(args0, Arg(name: name, value: value, pos: value.pos))
    if !is_op(ps, ")") { let _ = try need(ps, ",", "between arguments") }
  }
  return ok(args0)
}

fn parse_postfix(ps: Parser, first: Expr) -> Expr! {
  var e = first
  var links = 0
  while true {
    let t = cur(ps)
    if t.t != T_OP { break }
    links += 1
    if links > 1000 {
      return fail(ps.diags, "E0101", "code is nested too deeply (a chain of more than 1000 calls, indexes or fields)", cur_pos(ps), "split the expression into several statements")
    }
    // A '(' or '[' on a new line starts a new statement, never a call/index.
    if t.s == "(" && !t.nl {
      ps.p += 1
      let call_args = try parse_args(ps)
      e = mk_expr(ExprKind.Call(e, call_args), e.pos)
    } else if t.s == "[" && !t.nl {
      ps.p += 1
      let idx = try parse_expr(ps, 1)
      let _ = try need(ps, "]", "to close index")
      e = mk_expr(ExprKind.Index(e, idx), tok_pos(ps, t))
    } else if t.s == "." && peek_at(ps, 1).t == T_INT && !peek_at(ps, 1).nl {
      // `t.0`: a part of a tuple, written as a plain decimal number
      let part = peek_at(ps, 1).s
      if len(part) == 0 || (len(part) > 1 && part[0] == '0') || !all_digits(part) {
        ps.p += 1
        return perr(ps, "a tuple part is written as a plain number: `t.0`, `t.1`, ...", "write the part without a prefix, leading zero or `_`")
      }
      ps.p += 2
      e = mk_expr(ExprKind.Field(e, "_" + Str(ps.toks[ps.p - 1].n)), tok_pos(ps, t))
    } else if t.s == "." && peek_at(ps, 1).t == T_FLOAT && is_index_pair(peek_at(ps, 1).s) {
      // `t.0.1` comes from the lexer as `t`, `.`, `0.1`
      let text = peek_at(ps, 1).s
      let dot = find(text, ".", 0)
      ps.p += 2
      e = mk_expr(ExprKind.Field(e, "_" + substr(text, 0, dot)), tok_pos(ps, t))
      e = mk_expr(ExprKind.Field(e, "_" + substr(text, dot + 1, len(text))), tok_pos(ps, t))
    } else if t.s == "." {
      ps.p += 1
      let name = try ident(ps, "field name")
      e = mk_expr(ExprKind.Field(e, name), tok_pos(ps, t))
    } else {
      break
    }
  }
  return ok(e)
}

fn parse_params(ps: Parser) -> [Param]! {
  let params: [Param] = []
  while !eat_op(ps, ")") {
    let ppos = cur_pos(ps)
    let pname = try ident(ps, "parameter name")
    let _ = try need(ps, ":", "after parameter name (parameters need explicit types, e.g. '" + pname + ": Int')")
    push(params, Param(name: pname, ty: try parse_type(ps), pos: ppos))
    if !is_op(ps, ")") { let _ = try need(ps, ",", "between parameters") }
  }
  return ok(params)
}

fn parse_primary(ps: Parser) -> Expr! {
  let t = cur(ps)
  let at = cur_pos(ps)
  if t.t == T_INT {
    ps.p += 1
    if t.big { return fail(ps.diags, "E0005", "integer literal out of range for Int (64-bit signed)", at, "") }
    return ok(mk_expr(ExprKind.IntLit(t.n), at))
  }
  if t.t == T_FLOAT {
    ps.p += 1
    return ok(mk_expr(ExprKind.FloatLit(t.s), at))
  }
  if t.t == T_STR {
    ps.p += 1
    return ok(mk_expr(ExprKind.StrLit(t.s), at))
  }
  if t.t == T_ID {
    ps.p += 1
    return ok(mk_expr(ExprKind.Ident(t.s), at))
  }
  if t.t == T_KW {
    if t.s == "true" || t.s == "false" {
      ps.p += 1
      return ok(mk_expr(ExprKind.BoolLit(t.s == "true"), at))
    }
    if t.s == "none" {
      ps.p += 1
      return ok(mk_expr(ExprKind.NoneLit, at))
    }
    if t.s == "fn" {
      // anonymous function: fn(x: Int) -> Int { return x + 1 }
      let start = ps.p
      ps.p += 1
      let _ = try need(ps, "(", "after 'fn' (anonymous functions have no name)")
      let params = try parse_params(ps)
      var ret: TypeNode? = none
      if eat_op(ps, "->") { ret = some(try parse_type(ps)) }
      let effects = try parse_effects(ps)
      let body = try parse_block(ps)
      let tparams: [Str] = []
      let decl = FnDecl(name: "", is_pub: false, tparams: tparams, params: params, ret: ret, effects: effects, body: body,
        pos: at, end_pos: prev_pos(ps), prelude: false, tok_start: start)
      return ok(mk_expr(ExprKind.Lambda(decl), at))
    }
    if t.s == "some" {
      ps.p += 1
      let _ = try need(ps, "(", "after 'some'")
      let e = try parse_expr(ps, 1)
      let _ = try need(ps, ")", "")
      return ok(mk_expr(ExprKind.SomeOf(e), at))
    }
  }
  if t.t == T_OP {
    if t.s == "(" {
      ps.p += 1
      let e = try parse_expr(ps, 1)
      if is_op(ps, ",") {
        // a tuple `(a, b)` is a value of the standard struct Tuple2 (up to four parts)
        let parts = [e]
        while eat_op(ps, ",") {
          if is_op(ps, ")") { break }
          push(parts, try parse_expr(ps, 1))
        }
        if len(parts) > 4 { return perr(ps, "a tuple has at most 4 parts", "use a struct with named fields") }
        if len(parts) < 2 { return perr(ps, "a tuple has at least 2 parts", "for one value leave out the comma: `(x)` is x") }
        let _ = try need(ps, ")", "to close the tuple")
        let fields: [Arg] = []
        for i, x in parts { push(fields, Arg(name: "_" + Str(i), value: x, pos: x.pos)) }
        let tup = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident("tuple@" + Str(len(parts))), at), fields), at)
        tup.internal = true
        return ok(tup)
      }
      let _ = try need(ps, ")", "to close parenthesized expression")
      return ok(e)
    }
    if t.s == "[" {
      ps.p += 1
      let elems: [Expr] = []
      if eat_op(ps, "]") { return ok(mk_expr(ExprKind.ArrayLit(elems), at)) }
      let first = try parse_expr(ps, 1)
      if eat_op(ps, ";") {
        let count = try parse_expr(ps, 1)
        let _ = try need(ps, "]", "to close array")
        return ok(mk_expr(ExprKind.Repeat(first, count), at))
      }
      push(elems, first)
      while !eat_op(ps, "]") {
        let _ = try need(ps, ",", "between array elements")
        if eat_op(ps, "]") { break }
        push(elems, try parse_expr(ps, 1))
      }
      return ok(mk_expr(ExprKind.ArrayLit(elems), at))
    }
  }
  var hint = ""
  if t.t == T_OP && t.s == "{" && ps.p > 0 {
    let before = ps.toks[ps.p - 1]
    if before.t == T_ID && len(before.s) > 0 && before.s[0] >= 'A' && before.s[0] <= 'Z' {
      hint = "struct values are written with parentheses: " + before.s + "(field: value, ...)"
    }
  }
  if t.t == T_OP && t.s == "{" && len(hint) == 0 {
    // A map literal: `{"a": 1, "b": 2}` is `__map_of(["a", "b"], [1, 2])`, with whole-number
    // keys `__imap_of([...], [...])`, and `{}` is `map_new()`.
    ps.p += 1
    let keys: [Expr] = []
    let values: [Expr] = []
    var int_keys = false
    while !eat_op(ps, "}") {
      if cur(ps).t == T_EOF { return perr(ps, "expected '}' to close the map, found end of file", "") }
      if len(keys) == 0 { int_keys = cur(ps).t == T_INT || (is_op(ps, "-") && peek_at(ps, 1).t == T_INT) }
      push(keys, try parse_expr(ps, 2))
      let _ = try need(ps, ":", "between a key and its value in a map `{key: value, ...}`")
      push(values, try parse_expr(ps, 1))
      if !eat_op(ps, ",") && !is_op(ps, "}") { return perr(ps, "expected ',' or '}' in a map, found " + show_cur(ps), "") }
    }
    if len(keys) == 0 {
      let no_args: [Arg] = []
      let empty_map = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident("__map_empty"), at), no_args), at)
      empty_map.internal = true
      return ok(empty_map)
    }
    var maker = "__map_of"
    if int_keys { maker = "__imap_of" }
    let lit_args = [Arg(name: "", value: mk_expr(ExprKind.ArrayLit(keys), at), pos: at), Arg(name: "", value: mk_expr(ExprKind.ArrayLit(values), at), pos: at)]
    let map_lit = mk_expr(ExprKind.Call(mk_expr(ExprKind.Ident(maker), at), lit_args), at)
    map_lit.internal = true
    return ok(map_lit)
  }
  if t.t == T_KW && (t.s == "match" || t.s == "if") {
    hint = "`" + t.s + "` gives a value only as `let x = match ...`, `x = match ...` or `return match ...` (each arm ending with its value); inside a larger expression it is a statement"
    if t.s == "if" { hint = "`if` is a statement: for two values write `cond ? a : b`" }
  }
  return perr(ps, "expected expression, found " + show(t), hint)
}

fn parse_fn(ps: Parser, is_pub: Bool, at: Pos, start: Int) -> FnDecl! {
  ps.p += 1
  let name = try ident(ps, "function name")
  let tparams = try parse_type_params(ps)
  ps.tps = tparams
  let _ = try need(ps, "(", "after function name")
  let params = try parse_params(ps)
  var ret: TypeNode? = none
  if eat_op(ps, "->") { ret = some(try parse_type(ps)) }
  let effects = try parse_effects(ps)
  let body = try parse_block(ps)
  return ok(FnDecl(name: qual(ps, name), is_pub: is_pub, tparams: tparams, params: params, ret: ret, effects: effects, body: body,
    pos: at, end_pos: prev_pos(ps), prelude: false, tok_start: start))
}

fn parse_item(ps: Parser) -> Item! {
  let at = cur_pos(ps)
  ps.tps = [ps.modname]
  let start = ps.p
  var is_pub = false
  if eat_kw(ps, "pub") { is_pub = true }
  let t = cur(ps)
  if t.t == T_KW && t.s == "fn" { return ok(Item.Fn(try parse_fn(ps, is_pub, at, start))) }
  if is_pub { return perr(ps, "'pub' can only be applied to functions", "") }
  if t.t == T_KW && t.s == "struct" {
    ps.p += 1
    let name = try ident(ps, "struct name")
    let tparams = try parse_type_params(ps)
    ps.tps = tparams
    let _ = try need(ps, "{", "")
    let fields: [FieldDecl] = []
    while !eat_op(ps, "}") {
      if eat_op(ps, ",") || eat_op(ps, ";") { continue }
      let fpos = cur_pos(ps)
      // every field can be assigned; `var` in front of one is accepted and means nothing more
      let _ = eat_kw(ps, "var")
      let is_mut = true
      let fname = try ident(ps, "field name")
      let _ = try need(ps, ":", "after field name")
      push(fields, FieldDecl(name: fname, ty: try parse_type(ps), is_mut: is_mut, pos: fpos))
    }
    return ok(Item.Struct(StructDecl(name: qual(ps, name), tparams: tparams, fields: fields, pos: at, prelude: false)))
  }
  if t.t == T_KW && t.s == "enum" {
    ps.p += 1
    let name = try ident(ps, "enum name")
    let tparams = try parse_type_params(ps)
    ps.tps = tparams
    let _ = try need(ps, "{", "")
    let variants: [VariantDecl] = []
    while !eat_op(ps, "}") {
      if eat_op(ps, ",") || eat_op(ps, ";") { continue }
      let vpos = cur_pos(ps)
      let vname = try ident(ps, "variant name")
      let fields: [TypeNode] = []
      if is_op(ps, "(") && !cur(ps).nl {
        ps.p += 1
        while !eat_op(ps, ")") {
          push(fields, try parse_type(ps))
          if !is_op(ps, ")") { let _ = try need(ps, ",", "between variant payload types") }
        }
      }
      push(variants, VariantDecl(name: vname, fields: fields, pos: vpos))
    }
    return ok(Item.Enum(EnumDecl(name: qual(ps, name), tparams: tparams, variants: variants, pos: at, prelude: false)))
  }
  if t.t == T_KW && t.s == "const" {
    ps.p += 1
    let name = try ident(ps, "constant name")
    let _ = try need(ps, ":", "after constant name (constants need an explicit type)")
    let ty = try parse_type(ps)
    let _ = try need(ps, "=", "")
    let value = try parse_expr(ps, 1)
    return ok(Item.Const(ConstDecl(name: qual(ps, name), ty: ty, value: value, pos: at, prelude: false)))
  }
  if t.t == T_KW && t.s == "import" {
    ps.p += 1
    let s = cur(ps)
    if s.t != T_STR {
      return perr(ps, "expected a file path string after 'import', found " + show(s), "write: import \"lib/util.ink\"")
    }
    ps.p += 1
    var modname = ""
    if cur(ps).t == T_ID && cur(ps).s == "as" && !cur(ps).nl {
      ps.p += 1
      modname = try ident(ps, "module name after 'as'")
    }
    return ok(Item.Import(s.s, modname, at))
  }
  return perr(ps, "expected a top-level declaration (import, fn, struct, enum, const), found " + show(t),
    "statements must be inside a function, e.g. `fn main() uses io { ... }`")
}

// Parses a whole file.
// Names declared at the top level of a file (used to qualify them in a module).
fn scan_decls(toks: [Token]) -> [Str] {
  let out: [Str] = []
  var depth = 0
  for i in 0..len(toks) {
    let t = toks[i]
    if t.t == T_OP && t.s == "{" { depth += 1 }
    if t.t == T_OP && t.s == "}" { depth -= 1 }
    if depth == 0 && t.t == T_KW && (t.s == "fn" || t.s == "struct" || t.s == "enum" || t.s == "const") && i + 1 < len(toks) && toks[i + 1].t == T_ID {
      push(out, toks[i + 1].s)
    }
  }
  return out
}

fn module_decls(toks: [Token], modname: Str) -> [Str] {
  if len(modname) == 0 { return [modname] }
  return scan_decls(toks)
}

// In a file imported `as m`, the declarations are named m.name; this is the
// name that `n` refers to when it is used as a declaration, type or enum name.
fn qual(ps: Parser, n: Str) -> Str {
  if len(ps.modname) == 0 { return n }
  for t in ps.tps {
    if t == n { return n } // a type parameter of the declaration being parsed
  }
  for d in ps.decls {
    if d == n { return ps.modname + "." + n }
  }
  return n
}

// `modname` is the module name the file was imported as ("" for none).
fn parse(toks: [Token], diags: [Diag], file: Int, modname: Str) -> [Item]! {
  let ps = Parser(toks: toks, p: 0, diags: diags, file: file, split: -1, depth: 0, chain: 0, extra: [], arm_mode: 0, arm_target: "", modname: modname, decls: module_decls(toks, modname), tps: [modname])
  let items: [Item] = []
  while cur(ps).t != T_EOF {
    if eat_op(ps, ";") { continue }
    push(items, try parse_item(ps))
  }
  return ok(items)
}

// Parses a fresh copy of the function declaration that starts at token `start`
// (used for each instance of a generic function, because checking annotates the tree).
fn parse_fn_at(toks: [Token], start: Int, diags: [Diag], file: Int, modname: Str) -> FnDecl! {
  let ps = Parser(toks: toks, p: start, diags: diags, file: file, split: -1, depth: 0, chain: 0, extra: [], arm_mode: 0, arm_target: "", modname: modname, decls: module_decls(toks, modname), tps: [modname])
  let at = cur_pos(ps)
  let is_pub = eat_kw(ps, "pub")
  return parse_fn(ps, is_pub, at, start)
}
