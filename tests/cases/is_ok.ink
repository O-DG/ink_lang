// is_ok / is_err ask a result which side it holds; JSON readers give none / [] for another kind.
struct Box { var n: Int, items: [Int] }

fn half(n: Int) -> Int! {
  if n % 2 != 0 { return err("odd") }
  return ok(n / 2)
}

fn name_of(n: Int) -> Str! {
  if n < 0 { return err("negative") }
  return ok("n" + Str(n))
}

fn bump(b: Box) {
  b.n += 1
  push(b.items, b.n)
}

fn main() uses io {
  print(Str(is_ok(half(4))) + " " + Str(is_err(half(4))) + " " + Str(is_ok(half(3))) + " " + Str(is_err(half(3))))
  print(Str(is_ok(name_of(1))) + " " + Str(is_err(name_of(-1))))
  let b = Box(n: 0, items: [])
  bump(b)
  bump(b)
  print(Str(b.n) + " " + Str(len(b.items)))
  let j = Json.Obj([JsonField(key: "a", value: Json.Int(1)), JsonField(key: "b", value: Json.Arr([Json.Bool(true), Json.Null]))])
  print(json_text(j))
  print(Str(len(json_items(j))) + " " + Str(is_none(json_field(Json.Int(3), "a"))) + " " + Str(is_none(json_int(Json.Str("x")))))
}
//> true false false true
//> true true
//> 2 2
//> {"a":1,"b":[true,null]}
//> 0 true true
