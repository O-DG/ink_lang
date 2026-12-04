import { InkError } from './diag.js';
import { lex } from './lexer.js';

// Binary operator precedence (higher binds tighter). Bitwise operators bind
// tighter than comparisons (unlike C), so `a & mask == 0` means `(a & mask) == 0`.
const PREC = {
  '??': 1,
  '||': 2,
  '&&': 3,
  '==': 4, '!=': 4, '<': 4, '<=': 4, '>': 4, '>=': 4,
  '|': 5,
  '^': 6,
  '&': 7,
  '<<': 8, '>>': 8,
  '+': 9, '-': 9, '+%': 9, '-%': 9,
  '*': 10, '/': 10, '%': 10, '*%': 10,
};
const ASSIGN_OPS = new Set(['=', '+=', '-=', '*=', '/=', '%=']);

// `modname` is the module name the file was imported as ('' for none).
export function parse(src, file = null, modname = '') {
  const toks = lex(src);
  let p = 0;
  // In a file imported `as m`, the declarations are named m.name; qual(n) is the
  // name that `n` refers to when it is used as a declaration, type or enum name.
  const decls = new Set();
  if (modname) {
    let d = 0;
    toks.forEach((t, i) => {
      if (t.t === 'op' && t.v === '{') d++;
      if (t.t === 'op' && t.v === '}') d--;
      if (d === 0 && t.t === 'kw' && ['fn', 'struct', 'enum', 'const'].includes(t.v) && toks[i + 1]?.t === 'id') decls.add(toks[i + 1].v);
    });
  }
  let tps = []; // type parameters of the declaration being parsed: never module declarations
  const qual = (n) => (modname && decls.has(n) && !tps.includes(n) ? `${modname}.${n}` : n);
  // Bounded nesting: the parser, the checker and the back ends all recurse over the tree.
  let depth = 0;
  const nested = (parse) => () => {
    if (depth >= 256) throw new InkError('E0101', 'code is nested too deeply (more than 256 levels)', pos(toks[p]), 'split deeply nested expressions or blocks into separate functions');
    depth++;
    try { return parse(); } finally { depth--; }
  };
  const peek = () => toks[p];
  const pos = (t = toks[p]) => ({ line: t.line, col: t.col, file });
  const show = (t) => t.t === 'eof' ? 'end of file' : t.t === 'str' ? 'string literal' : `'${t.v}'`;
  const fail = (msg, hint, t = toks[p]) => { throw new InkError('E0100', msg, pos(t), hint); };
  const isOp = (v) => toks[p].t === 'op' && toks[p].v === v;
  const isKw = (v) => toks[p].t === 'kw' && toks[p].v === v;
  const eatOp = (v) => { if (isOp(v)) { p++; return true; } return false; };
  const eatKw = (v) => { if (isKw(v)) { p++; return true; } return false; };
  const expectOp = (v, ctx) => { if (!eatOp(v)) fail(`expected '${v}'${ctx ? ' ' + ctx : ''}, found ${show(toks[p])}`); };
  const expectKw = (v) => { if (!eatKw(v)) fail(`expected '${v}', found ${show(toks[p])}`); };
  const ident = (what = 'identifier') => {
    const t = toks[p];
    if (t.t !== 'id') fail(`expected ${what}, found ${show(t)}`, t.t === 'kw' ? `'${t.v}' is a reserved keyword and cannot be used as a name` : null);
    p++;
    return t.v;
  };

  const parseType = nested(parseType1);
  function parseType1() {
    const at = pos();
    let ty;
    if (eatOp('[')) {
      const elem = parseType();
      expectOp(']', 'to close array type');
      ty = { k: 'array', elem, pos: at };
    } else if (eatOp('(')) { // parenthesized type, e.g. (fn() -> Int)?
      ty = parseType();
      expectOp(')', 'to close parenthesized type');
    } else if (eatKw('fn')) { // function type: fn(A, B) -> R uses io
      expectOp('(', "after 'fn' in a function type");
      const params = [];
      while (!eatOp(')')) {
        params.push(parseType());
        if (!isOp(')')) expectOp(',', 'between parameter types');
      }
      const ret = eatOp('->') ? parseType() : null;
      const effects = [];
      if (eatKw('uses')) { do { effects.push({ name: ident('effect name'), pos: pos(toks[p - 1]) }); } while (eatOp(',')); }
      return { k: 'fn', params, ret, effects, pos: at };
    } else {
      let tname = ident('type name');
      if (isOp('.') && toks[p + 1].t === 'id') { p++; tname = `${tname}.${ident('type name')}`; } // a type of another module: m.Name
      else tname = qual(tname);
      ty = { k: 'name', name: tname, args: [], pos: at };
      if (isOp('<')) { // type arguments: Pair<Int, Str>
        p++;
        for (;;) {
          ty.args.push(parseType());
          if (eatOp(',')) continue;
          // `>>` and `>=` may be glued to the closing `>` of nested type arguments
          if (isOp('>>')) { toks[p] = { ...toks[p], v: '>', col: toks[p].col + 1 }; break; }
          if (isOp('>=')) { toks[p] = { ...toks[p], v: '=', col: toks[p].col + 1 }; break; }
          expectOp('>', 'to close type arguments');
          break;
        }
      }
    }
    for (;;) {
      if (isOp('?') || isOp('??')) {
        const two = toks[p].v === '??';
        p++;
        ty = { k: 'opt', inner: ty, pos: at };
        if (two) ty = { k: 'opt', inner: ty, pos: at };
      } else if (isOp('!')) {
        p++;
        ty = { k: 'res', inner: ty, pos: at };
      } else if (isOp('!=')) { // `let x: Int!= ...` — split the token into `!` and `=`
        toks[p] = { ...toks[p], v: '=', col: toks[p].col + 1 };
        ty = { k: 'res', inner: ty, pos: at };
      } else break;
    }
    return ty;
  }

  // Optional type parameters of a declaration: <T, U>
  function parseTypeParams() {
    const tparams = [];
    if (!eatOp('<')) return tparams;
    do { tparams.push(ident('type parameter name')); } while (eatOp(','));
    expectOp('>', 'to close type parameters');
    return tparams;
  }

  function parseBlock() {
    expectOp('{', 'to start a block');
    const stmts = [];
    while (!isOp('}')) {
      if (toks[p].t === 'eof') fail("expected '}' to close block, found end of file");
      if (eatOp(';')) continue;
      stmts.push(parseStmt());
    }
    p++;
    return stmts;
  }

  const parseStmt = nested(parseStmt1);
  function parseStmt1() {
    const t = toks[p];
    const at = pos();
    if (t.t === 'kw') {
      switch (t.v) {
        case 'let': case 'var': {
          p++;
          const name = ident('variable name');
          let type = null;
          if (eatOp(':')) type = parseType();
          expectOp('=', `after variable name (every variable must be initialized)`);
          const init = parseExpr();
          return { kind: 'let', mut: t.v === 'var', name, type, init, pos: at };
        }
        case 'if': return parseIf();
        case 'while': {
          p++;
          const cond = parseExpr();
          const body = parseBlock();
          return { kind: 'while', cond, body, pos: at };
        }
        case 'for': {
          p++;
          const name = ident('loop variable name');
          expectKw('in');
          const from = parseExpr();
          if (eatOp('..')) {
            const to = parseExpr();
            const body = parseBlock();
            return { kind: 'for', name, from, to, body, pos: at };
          }
          const body = parseBlock();
          return { kind: 'forin', name, iter: from, body, pos: at };
        }
        case 'return': {
          p++;
          let value = null;
          if (!toks[p].nl && !isOp('}') && !isOp(';') && toks[p].t !== 'eof') value = parseExpr();
          return { kind: 'return', value, pos: at };
        }
        case 'break': p++; return { kind: 'break', pos: at };
        case 'continue': p++; return { kind: 'continue', pos: at };
        case 'match': return parseMatch();
        case 'fn': case 'struct': case 'enum': case 'const': case 'pub': case 'import':
          fail(`'${t.v}' declarations are only allowed at the top level of a file`);
      }
    }
    const e = parseExpr();
    if (toks[p].t === 'op' && ASSIGN_OPS.has(toks[p].v)) {
      const op = toks[p].v;
      if (e.kind !== 'ident' && e.kind !== 'index' && e.kind !== 'field') fail('invalid assignment target', 'only variables, array elements `a[i]` and struct fields `s.f` can be assigned');
      p++;
      const value = parseExpr();
      return { kind: 'assign', op, target: e, value, pos: at };
    }
    return { kind: 'expr', expr: e, pos: at };
  }

  const parseIf = nested(parseIf1);
  function parseIf1() {
    const at = pos();
    expectKw('if');
    const cond = parseExpr();
    const then = parseBlock();
    let els = null;
    if (eatKw('else')) {
      if (isKw('if')) els = [parseIf()];
      else els = parseBlock();
    }
    return { kind: 'if', cond, then, else: els, pos: at };
  }

  function parseMatch() {
    const at = pos();
    expectKw('match');
    const subject = parseExpr();
    expectOp('{', 'to start match arms');
    const arms = [];
    while (!eatOp('}')) {
      if (eatOp(',') || eatOp(';')) continue;
      const pat = parsePattern();
      const body = parseBlock();
      arms.push({ pat, body });
    }
    return { kind: 'match', subject, arms, pos: at };
  }

  function parsePattern() {
    const at = pos();
    if (eatKw('none')) return { k: 'none', pos: at };
    if (eatKw('some')) {
      expectOp('(', "after 'some' in pattern");
      const bind = ident('binding name');
      expectOp(')');
      return { k: 'some', bind, pos: at };
    }
    const first = ident('pattern');
    if (first === '_') return { k: 'wild', pos: at };
    if ((first === 'ok' || first === 'err') && isOp('(')) {
      p++;
      const bind = ident('binding name');
      expectOp(')');
      return { k: first, bind, pos: at };
    }
    if (!eatOp('.')) fail(`expected '.' in pattern`, `enum patterns are written 'EnumName.Variant' or 'EnumName.Variant(a, b)'; other patterns: some(x), none, ok(x), err(e), _`);
    let ename = qual(first);
    let variant = ident('variant name');
    if (isOp('.')) { p++; ename = `${first}.${variant}`; variant = ident('variant name'); } // an enum of another module: m.Enum.Variant
    const binds = [];
    if (isOp('(') && !toks[p].nl) {
      p++;
      while (!eatOp(')')) {
        binds.push({ name: ident('binding name'), pos: pos(toks[p - 1]) });
        if (!isOp(')')) expectOp(',', 'between pattern bindings');
      }
    }
    return { k: 'variant', enum: ename, variant, binds, pos: at };
  }

  function parseExpr(minPrec = 1) {
    let left = parseUnary();
    for (;;) {
      const t = toks[p];
      if (t.t !== 'op') break;
      const prec = PREC[t.v];
      if (prec === undefined || prec < minPrec) break;
      p++;
      // `??` is right-associative; everything else is left-associative.
      const right = parseExpr(t.v === '??' ? prec : prec + 1);
      left = { kind: 'binary', op: t.v, l: left, r: right, pos: pos(t) };
      if (prec === 4 && toks[p].t === 'op' && PREC[toks[p].v] === 4) {
        fail('comparison operators cannot be chained', 'write `a < b && b < c` instead of `a < b < c`');
      }
    }
    return left;
  }

  const parseUnary = nested(parseUnary1);
  function parseUnary1() {
    const t = toks[p];
    if (t.t === 'op' && (t.v === '-' || t.v === '!')) {
      p++;
      if (t.v === '-' && toks[p].t === 'int' && !(toks[p + 1].t === 'op' && toks[p + 1].v === '.')) {
        const lit = toks[p++];
        return parsePostfix({ kind: 'int', value: -lit.v, pos: pos(t) });
      }
      const e = parseUnary();
      return { kind: 'unary', op: t.v, e, pos: pos(t) };
    }
    if (t.t === 'kw' && t.v === 'try') {
      p++;
      return { kind: 'try', e: parseUnary(), pos: pos(t) };
    }
    return parsePostfix(parsePrimary());
  }

  function parseArgs() {
    const args = [];
    while (!eatOp(')')) {
      let name = null;
      if (toks[p].t === 'id' && toks[p + 1].t === 'op' && toks[p + 1].v === ':') {
        name = toks[p].v;
        p += 2;
      }
      const value = parseExpr();
      args.push({ name, value, pos: value.pos });
      if (!isOp(')')) expectOp(',', 'between arguments');
    }
    return args;
  }

  function parsePostfix(e) {
    for (;;) {
      const t = toks[p];
      if (t.t !== 'op') break;
      // A '(' or '[' on a new line starts a new statement, never a call/index.
      if (t.v === '(' && !t.nl) {
        p++;
        e = { kind: 'call', callee: e, args: parseArgs(), pos: e.pos };
      } else if (t.v === '[' && !t.nl) {
        p++;
        const idx = parseExpr();
        expectOp(']', 'to close index');
        e = { kind: 'index', e, idx, pos: pos(t) };
      } else if (t.v === '.') {
        p++;
        e = { kind: 'field', e, name: ident('field name'), pos: pos(t) };
      } else break;
    }
    return e;
  }

  function parsePrimary() {
    const t = toks[p];
    const at = pos();
    switch (t.t) {
      case 'int':
        p++;
        if (t.v === (1n << 63n)) throw new InkError('E0005', 'integer literal out of range for Int (64-bit signed)', at);
        return { kind: 'int', value: t.v, pos: at };
      case 'float': p++; return { kind: 'float', value: t.v, text: t.text, pos: at };
      case 'str': p++; return { kind: 'str', bytes: t.v, pos: at };
      case 'id': p++; return { kind: 'ident', name: t.v, pos: at };
      case 'kw':
        if (t.v === 'true' || t.v === 'false') { p++; return { kind: 'bool', value: t.v === 'true', pos: at }; }
        if (t.v === 'none') { p++; return { kind: 'none', pos: at }; }
        if (t.v === 'fn') { // anonymous function: fn(x: Int) -> Int { return x + 1 }
          p++;
          expectOp('(', "after 'fn' (anonymous functions have no name)");
          const params = [];
          while (!eatOp(')')) {
            const ppos = pos();
            const pname = ident('parameter name');
            expectOp(':', `after parameter name (parameters need explicit types, e.g. '${pname}: Int')`);
            params.push({ name: pname, type: parseType(), pos: ppos });
            if (!isOp(')')) expectOp(',', 'between parameters');
          }
          const ret = eatOp('->') ? parseType() : null;
          const effects = [];
          if (eatKw('uses')) { do { effects.push({ name: ident('effect name'), pos: pos(toks[p - 1]) }); } while (eatOp(',')); }
          const body = parseBlock();
          return { kind: 'lambda', params, ret, effects, body, pos: at, endPos: pos(toks[p - 1]) };
        }
        if (t.v === 'some') {
          p++;
          expectOp('(', "after 'some'");
          const e = parseExpr();
          expectOp(')');
          return { kind: 'some', e, pos: at };
        }
        break;
      case 'op':
        if (t.v === '(') {
          p++;
          const e = parseExpr();
          expectOp(')', 'to close parenthesized expression');
          return e;
        }
        if (t.v === '[') {
          p++;
          if (eatOp(']')) return { kind: 'array', elems: [], pos: at };
          const first = parseExpr();
          if (eatOp(';')) {
            const count = parseExpr();
            expectOp(']', 'to close array');
            return { kind: 'repeat', value: first, count, pos: at };
          }
          const elems = [first];
          while (!eatOp(']')) {
            expectOp(',', 'between array elements');
            if (eatOp(']')) break;
            elems.push(parseExpr());
          }
          return { kind: 'array', elems, pos: at };
        }
        break;
    }
    fail(`expected expression, found ${show(t)}`);
  }

  function parseItem() {
    tps = [];
    const at = pos();
    let pub = false;
    if (eatKw('pub')) pub = true;
    const t = toks[p];
    if (t.t === 'kw' && t.v === 'fn') {
      p++;
      const name = qual(ident('function name'));
      const tparams = parseTypeParams();
      tps = tparams;
      expectOp('(', 'after function name');
      const params = [];
      while (!eatOp(')')) {
        const ppos = pos();
        const pname = ident('parameter name');
        expectOp(':', `after parameter name (parameters need explicit types, e.g. '${pname}: Int')`);
        params.push({ name: pname, type: parseType(), pos: ppos });
        if (!isOp(')')) expectOp(',', 'between parameters');
      }
      let ret = null;
      if (eatOp('->')) ret = parseType();
      const effects = [];
      if (eatKw('uses')) {
        do { effects.push({ name: ident('effect name'), pos: pos(toks[p - 1]) }); } while (eatOp(','));
      }
      const body = parseBlock();
      return { kind: 'fn', pub, name, tparams, params, ret, effects, body, pos: at, endPos: pos(toks[p - 1]) };
    }
    if (pub) fail("'pub' can only be applied to functions");
    if (t.t === 'kw' && t.v === 'struct') {
      p++;
      const name = qual(ident('struct name'));
      const tparams = parseTypeParams();
      tps = tparams;
      expectOp('{');
      const fields = [];
      while (!eatOp('}')) {
        if (eatOp(',') || eatOp(';')) continue;
        const fpos = pos();
        const mut = eatKw('var');
        const fname = ident('field name');
        expectOp(':', 'after field name');
        fields.push({ name: fname, type: parseType(), mut, pos: fpos });
      }
      return { kind: 'struct', name, tparams, fields, pos: at };
    }
    if (t.t === 'kw' && t.v === 'enum') {
      p++;
      const name = qual(ident('enum name'));
      const tparams = parseTypeParams();
      tps = tparams;
      expectOp('{');
      const variants = [];
      while (!eatOp('}')) {
        if (eatOp(',') || eatOp(';')) continue;
        const vpos = pos();
        const vname = ident('variant name');
        const fields = [];
        if (isOp('(') && !toks[p].nl) {
          p++;
          while (!eatOp(')')) {
            fields.push(parseType());
            if (!isOp(')')) expectOp(',', 'between variant payload types');
          }
        }
        variants.push({ name: vname, fields, pos: vpos });
      }
      return { kind: 'enum', name, tparams, variants, pos: at };
    }
    if (t.t === 'kw' && t.v === 'const') {
      p++;
      const name = qual(ident('constant name'));
      expectOp(':', 'after constant name (constants need an explicit type)');
      const type = parseType();
      expectOp('=');
      const value = parseExpr();
      return { kind: 'const', name, type, value, pos: at };
    }
    if (t.t === 'kw' && t.v === 'import') {
      p++;
      const s = toks[p];
      if (s.t !== 'str') fail(`expected a file path string after 'import', found ${show(s)}`, 'write: import "lib/util.ink"');
      p++;
      let as = '';
      if (toks[p].t === 'id' && toks[p].v === 'as' && !toks[p].nl) { p++; as = ident("module name after 'as'"); }
      return { kind: 'import', path: new TextDecoder().decode(s.v), as, pos: at };
    }
    fail(`expected a top-level declaration (import, fn, struct, enum, const), found ${show(t)}`,
      'statements must be inside a function, e.g. `fn main() uses io { ... }`');
  }

  const items = [];
  while (toks[p].t !== 'eof') {
    if (eatOp(';')) continue;
    items.push(parseItem());
  }
  return items;
}
