struct Box { var n: Int }

fn bump(a: Int) -> Int {
  let b = Box(n: a)
  b.n += 9223372036854775807
  return b.n
}
