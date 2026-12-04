// Program model: types, syntax tree, and the information the checker attaches to it.
import "diag.ink"

// ---- types ----------------------------------------------------------------

enum Type {
  Int
  Float
  Bool
  Str
  Unit
  Never
  Err              // the type of an expression that already produced a diagnostic
  Array(Type)
  Opt(Type)
  Res(Type)
  Fn(FnType)
  Struct(Str)
  Enum(Str)
}

struct FnType { params: [Type], ret: Type, effects: [Str] }

// ---- type syntax ------------------------------------------------------------

struct EffectRef { name: Str, pos: Pos }

enum TypeNode {
  Name(Str, [TypeNode], Pos)
  Array(TypeNode, Pos)
  Opt(TypeNode, Pos)
  Res(TypeNode, Pos)
  Fn([TypeNode], TypeNode?, [EffectRef], Pos)
}

// ---- expressions ------------------------------------------------------------

enum ExprKind {
  IntLit(Int)
  FloatLit(Str)                 // literal text without underscores
  StrLit(Str)
  BoolLit(Bool)
  NoneLit
  SomeOf(Expr)
  Ident(Str)
  Unary(Str, Expr)
  Binary(Str, Expr, Expr)
  Call(Expr, [Arg])
  Index(Expr, Expr)
  Field(Expr, Str)
  ArrayLit([Expr])
  Repeat(Expr, Expr)
  Try(Expr)
  Lambda(FnDecl)
}

// What an identifier refers to (Expr.sym).
const SYM_NONE: Int = 0
const SYM_LOCAL: Int = 1        // num = local id
const SYM_CONST: Int = 2        // ref = constant name
const SYM_FN: Int = 3           // ref = function name

// How a call or field access was resolved (Expr.ck).
const CK_NONE: Int = 0
const CK_FN: Int = 1            // ref = function (instance) name
const CK_STRUCT: Int = 2        // ref = struct (instance) name
const CK_VARIANT: Int = 3       // ref = enum (instance) name, num = tag
const CK_CONV: Int = 4          // ref = "i2f" | "f2i" | "i2s" | "f2s" | "b2s"
const CK_BUILTIN: Int = 5       // ref = builtin name
const CK_INTR: Int = 6          // ref = intrinsic name
const CK_CLOSURE: Int = 7       // call of a function value
const CK_FIELD: Int = 8         // struct field: ref = struct name, num = field index

struct Expr {
  var kind: ExprKind            // rewritten only for method calls: x.f(a) becomes f(x, a)
  pos: Pos
  var ty: Type
  var sym: Int
  var num: Int
  var ref: Str
  var ck: Int
  var oty: Type                 // operand type of a binary operator
  var lam: FnInfo?              // checked anonymous function
  // used by the WebAssembly back end's optimizer:
  var rng: Int                  // value range: 0 = not computed, 1 = unknown, 2 = [rlo, rhi]
  var rlo: Int
  var rhi: Int
  var hv: Int                   // loop-invariant value hoisted into this wasm local (-1 = not hoisted)
  var hf: Int                   // ... and its "overflowed" flag local
  var pre: Bool                 // receiver of a method call: already checked, `ty` is valid
  var fx: Int                   // C back end: index of the unchecked element access proven safe for the loop being generated (-1 = none)
  var internal: Bool            // a call written by the parser or checker (map literal, `m[k]`, `try` in main, ...), which may name `__` functions
}

struct Arg { name: Str, value: Expr, pos: Pos }

fn mk_expr(kind: ExprKind, pos: Pos) -> Expr {
  return Expr(kind: kind, pos: pos, ty: Type.Unit, sym: SYM_NONE, num: 0, ref: "", ck: CK_NONE, oty: Type.Unit, lam: none,
    rng: 0, rlo: 0, rhi: 0, hv: -1, hf: -1, pre: false, fx: -1, internal: false)
}

// ---- statements -------------------------------------------------------------

enum StmtKind {
  Let(Bool, Str, TypeNode?, Expr)         // mutable?, name, annotation, initializer
  Assign(Str, Expr, Expr)                 // operator, target, value
  If(Expr, [Stmt], [Stmt]?)
  While(Expr, [Stmt])
  For(Str, Expr, Expr, [Stmt])
  ForIn(Str, Expr, [Stmt])
  Return(Expr?)
  Break
  Continue
  Match(Expr, [Arm])
  ExprStmt(Expr)
}

// How a match was resolved (Stmt.mk).
const MK_NONE: Int = 0
const MK_TAG: Int = 1           // enum without payloads
const MK_ENUM: Int = 2
const MK_OPT: Int = 3
const MK_RES: Int = 4

struct Stmt {
  var kind: StmtKind            // rewritten only for `m[k] = v` on a map: it becomes map_set(m, k, v)
  pos: Pos
  var local: Int                // local id declared by let / for
  var oty: Type                 // operand type of a compound assignment
  var has_break: Bool           // loop contains a break
  var mk: Int
  var ename: Str                // matched enum (instance) name
}

fn mk_stmt(kind: StmtKind, pos: Pos) -> Stmt {
  return Stmt(kind: kind, pos: pos, local: -1, oty: Type.Unit, has_break: false, mk: MK_NONE, ename: "")
}

struct Bind { name: Str, pos: Pos }

enum Pattern {
  Wild(Pos)
  NoneP(Pos)
  SomeP(Str, Pos)
  OkP(Str, Pos)
  ErrP(Str, Pos)
  Variant(Str, Str, [Bind], Pos)          // enum name, variant name, bindings
}

struct Arm {
  pat: Pattern
  body: [Stmt]
  var tag: Int
  var locals: [Int]             // local ids of the bindings; -1 for `_`
}

// ---- declarations -----------------------------------------------------------

struct Param { name: Str, ty: TypeNode, pos: Pos }

struct FnDecl {
  name: Str
  is_pub: Bool
  tparams: [Str]
  params: [Param]
  ret: TypeNode?
  effects: [EffectRef]
  body: [Stmt]
  pos: Pos
  end_pos: Pos
  var prelude: Bool
  tok_start: Int                // index of the first token, to parse a fresh copy for a generic instance
}

struct FieldDecl { name: Str, ty: TypeNode, is_mut: Bool, pos: Pos }
struct StructDecl { name: Str, tparams: [Str], fields: [FieldDecl], pos: Pos, var prelude: Bool }
struct VariantDecl { name: Str, fields: [TypeNode], pos: Pos }
struct EnumDecl { name: Str, tparams: [Str], variants: [VariantDecl], pos: Pos, var prelude: Bool }
struct ConstDecl { name: Str, ty: TypeNode, value: Expr, pos: Pos, var prelude: Bool }

enum Item {
  Fn(FnDecl)
  Struct(StructDecl)
  Enum(EnumDecl)
  Const(ConstDecl)
  Import(Str, Str, Pos)                   // path, module name (`as name`, or ""), position
}

// ---- checked program ----------------------------------------------------------

struct ParamInfo { name: Str, ty: Type, pos: Pos }
struct Capture { outer: Int, inner: Int }

struct FnInfo {
  name: Str
  decl: FnDecl
  prelude: Bool
  is_pub: Bool
  is_lambda: Bool
  params: [ParamInfo]
  var ret: Type
  effects: [Str]
  calls: [Str]                  // names of the functions this one calls (shared with its lambdas)
  intr: [Str]                   // intrinsics used
  locals: [Type]                // type of every local, by id
  captures: [Capture]
  tparams: [Str]                // type parameters and their bindings, for a generic instance
  targs: [Type]
  tmpl: Str                     // name of the generic declaration, or ""
  var unknown_args: Bool        // generic body checked without concrete type arguments
  var broken: Bool              // the signature has an error
  var checked: Bool             // the body has been checked
}

struct FieldInfo { name: Str, ty: Type, is_mut: Bool }
struct StructInfo { name: Str, prelude: Bool, fields: [FieldInfo], tmpl: Str, targs: [Type] }
struct VariantInfo { name: Str, fields: [Type] }
struct EnumInfo { name: Str, prelude: Bool, variants: [VariantInfo], var plain: Bool, tmpl: Str, targs: [Type] }
struct ConstInfo { name: Str, decl: ConstDecl, var ty: Type, var value: Expr? }
