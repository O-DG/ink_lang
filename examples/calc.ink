// A calculator: tokenizer + recursive-descent parser + evaluator.
// Shows enums, match, result types (T!), `try`, structs with `var` fields,
// character literals and reading standard input.
//
//   echo "2 * (3 + 4) - 10 / 4" | ink run examples/calc.ink

enum Token {
  Num(Int)
  Plus
  Minus
  Star
  Slash
  LParen
  RParen
}

fn tokenize(src: Str) -> [Token]! {
  let out: [Token] = []
  let n = len(src)
  var i = 0
  while i < n {
    let c = src[i]
    if c == ' ' || c == '\t' {
      i += 1
      continue
    }
    if c >= '0' && c <= '9' {
      var value = 0
      while i < n && src[i] >= '0' && src[i] <= '9' {
        value = value * 10 + (src[i] - '0')
        i += 1
      }
      push(out, Token.Num(value))
      continue
    }
    if c == '+' { push(out, Token.Plus) }
    else if c == '-' { push(out, Token.Minus) }
    else if c == '*' { push(out, Token.Star) }
    else if c == '/' { push(out, Token.Slash) }
    else if c == '(' { push(out, Token.LParen) }
    else if c == ')' { push(out, Token.RParen) }
    else { return err("unexpected character '" + from_bytes([c]) + "' at column " + Str(i + 1)) }
    i += 1
  }
  return ok(out)
}

struct Parser { tokens: [Token], var pos: Int }

fn peek(p: Parser) -> Token? {
  if p.pos < len(p.tokens) { return some(p.tokens[p.pos]) }
  return none
}

// expr := term (('+' | '-') term)*
fn parse_expr(p: Parser) -> Int! {
  var left = try parse_term(p)
  while true {
    match peek(p) {
      some(tok) {
        match tok {
          Token.Plus {
            p.pos += 1
            left = left + try parse_term(p)
          }
          Token.Minus {
            p.pos += 1
            left = left - try parse_term(p)
          }
          _ { return ok(left) }
        }
      }
      none { return ok(left) }
    }
  }
}

// term := factor (('*' | '/') factor)*
fn parse_term(p: Parser) -> Int! {
  var left = try parse_factor(p)
  while true {
    match peek(p) {
      some(tok) {
        match tok {
          Token.Star {
            p.pos += 1
            left = left * try parse_factor(p)
          }
          Token.Slash {
            p.pos += 1
            let divisor = try parse_factor(p)
            if divisor == 0 { return err("division by zero") }
            left = left / divisor
          }
          _ { return ok(left) }
        }
      }
      none { return ok(left) }
    }
  }
}

// factor := NUMBER | '-' factor | '(' expr ')'
fn parse_factor(p: Parser) -> Int! {
  match peek(p) {
    none { return err("unexpected end of input") }
    some(tok) {
      p.pos += 1
      match tok {
        Token.Num(v) { return ok(v) }
        Token.Minus { return ok(-(try parse_factor(p))) }
        Token.LParen {
          let v = try parse_expr(p)
          match peek(p) {
            some(close) {
              match close {
                Token.RParen {
                  p.pos += 1
                  return ok(v)
                }
                _ { return err("expected ')'") }
              }
            }
            none { return err("expected ')' before end of input") }
          }
        }
        _ { return err("expected a number or '('") }
      }
    }
  }
}

fn evaluate(src: Str) -> Int! {
  let p = Parser(tokens: try tokenize(src), pos: 0)
  let value = try parse_expr(p)
  if p.pos != len(p.tokens) { return err("unexpected input after expression") }
  return ok(value)
}

fn main() uses io {
  var any = false
  while true {
    match read_line() {
      none { break }
      some(line) {
        any = true
        match evaluate(line) {
          ok(v) { print(line + " = " + Str(v)) }
          err(e) { print(line + " -> error: " + e) }
        }
      }
    }
  }
  if !any { print("usage: echo \"1 + 2 * 3\" | ink run examples/calc.ink") }
}
