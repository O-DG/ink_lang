// Generic functions, structs and enums (instantiated per concrete type).
struct Pair<A, B> { first: A, second: B }
struct Stack<T> { var items: [T] }
enum Tree<T> {
  Leaf
  Node(Tree<T>, T, Tree<T>)
}
enum Either<L, R> { Left(L), Right(R) }
struct Entry<V> { key: Str, var value: V }
struct Dict<V> { var entries: [Entry<V>] }

fn map<T, U>(xs: [T], f: fn(T) -> U) -> [U] {
  let out: [U] = []
  for x in xs { push(out, f(x)) }
  return out
}

fn filter<T>(xs: [T], keep: fn(T) -> Bool) -> [T] {
  let out: [T] = []
  for x in xs {
    if keep(x) { push(out, x) }
  }
  return out
}

fn fold<T, A>(xs: [T], init: A, f: fn(A, T) -> A) -> A {
  var acc = init
  for x in xs { acc = f(acc, x) }
  return acc
}

fn first<T>(xs: [T]) -> T? {
  if len(xs) == 0 { return none }
  return some(xs[0])
}

fn swap<A, B>(p: Pair<A, B>) -> Pair<B, A> { return Pair(first: p.second, second: p.first) }

fn stack_new<T>() -> Stack<T> {
  let items: [T] = []
  return Stack(items: items)
}
fn stack_push<T>(s: Stack<T>, v: T) { push(s.items, v) }
fn stack_pop<T>(s: Stack<T>) -> T? {
  if len(s.items) == 0 { return none }
  return some(pop(s.items))
}

fn insert(t: Tree<Int>, v: Int) -> Tree<Int> {
  match t {
    Tree.Leaf { return Tree.Node(Tree.Leaf, v, Tree.Leaf) }
    Tree.Node(l, x, r) {
      if v < x { return Tree.Node(insert(l, v), x, r) }
      return Tree.Node(l, x, insert(r, v))
    }
  }
}

fn size<T>(t: Tree<T>) -> Int {
  match t {
    Tree.Leaf { return 0 }
    Tree.Node(l, _, r) { return size(l) + 1 + size(r) }
  }
}

fn walk<T>(t: Tree<T>, out: [T]) {
  match t {
    Tree.Leaf { }
    Tree.Node(l, x, r) {
      walk(l, out)
      push(out, x)
      walk(r, out)
    }
  }
}

fn dict_new<V>() -> Dict<V> {
  let entries: [Entry<V>] = []
  return Dict(entries: entries)
}
fn dict_set<V>(d: Dict<V>, key: Str, value: V) {
  for e in d.entries {
    if e.key == key {
      e.value = value
      return
    }
  }
  push(d.entries, Entry(key: key, value: value))
}
fn dict_get<V>(d: Dict<V>, key: Str) -> V? {
  for e in d.entries {
    if e.key == key { return some(e.value) }
  }
  return none
}

fn largest<T>(xs: [T], less: fn(T, T) -> Bool) -> T {
  var best = xs[0]
  for x in xs {
    if less(best, x) { best = x }
  }
  return best
}

fn describe(e: Either<Int, Str>) -> Str {
  match e {
    Either.Left(n) { return "left " + Str(n) }
    Either.Right(s) { return "right " + s }
  }
}

fn ints(xs: [Int]) -> Str { return join(map(xs, fn(x: Int) -> Str { return Str(x) }), ",") }

fn main() uses io {
  let xs = [1, 2, 3, 4, 5]
  print(ints(map(xs, fn(x: Int) -> Int { return x * x })))
  print(join(map(xs, fn(x: Int) -> Str { return "#" + Str(x) }), " "))
  print(ints(filter(xs, fn(x: Int) -> Bool { return x > 2 })))
  print(Str(fold(xs, 0, fn(a: Int, x: Int) -> Int { return a + x })) + " " + fold(["a", "b"], ">", fn(a: Str, s: Str) -> Str { return a + s }))
  print(Str(first(xs) ?? -1) + " " + (first(["z"]) ?? "?"))
  let none_yet: [Float] = []
  print(Str(first(none_yet) ?? 0.5))
  let p = swap(Pair(first: 1, second: "one"))
  print(p.first + "=" + Str(p.second))
  let s: Stack<Str> = stack_new()
  stack_push(s, "a")
  stack_push(s, "b")
  print((stack_pop(s) ?? "-") + (stack_pop(s) ?? "-") + (stack_pop(s) ?? "-"))
  var t: Tree<Int> = Tree.Leaf
  for v in [5, 2, 8, 1, 9, 3] { t = insert(t, v) }
  let sorted: [Int] = []
  walk(t, sorted)
  print(Str(size(t)) + ": " + ints(sorted))
  let d: Dict<Int> = dict_new()
  dict_set(d, "one", 1)
  dict_set(d, "two", 2)
  dict_set(d, "one", 11)
  print(Str(dict_get(d, "one") ?? 0) + " " + Str(dict_get(d, "two") ?? 0) + " " + Str(dict_get(d, "three") ?? 0))
  print(Str(largest(xs, fn(a: Int, b: Int) -> Bool { return a < b })) + " " + largest(["pear", "fig", "banana"], fn(a: Str, b: Str) -> Bool { return len(a) < len(b) }))
  let es: [Either<Int, Str>] = [Either.Left(1), Either.Right("r")]
  for e in es { print(describe(e)) }
  let nested: Pair<Pair<Int, Int>, [Tree<Str>]> = Pair(first: Pair(first: 1, second: 2), second: [Tree.Leaf])
  print(Str(nested.first.second) + " " + Str(len(nested.second)) + " " + Str(size(nested.second[0])))
  let o: Pair<Int, Str?> = Pair(first: 1, second: none)
  print(o.second ?? "nothing")
  let empty: [Int] = []
  print(Str(largest(empty, fn(a: Int, b: Int) -> Bool { return a < b })))
}
//> 1,4,9,16,25
//> #1 #2 #3 #4 #5
//> 3,4,5
//> 15 >ab
//> 1 z
//> 0.5
//> one=1
//> ba-
//> 6: 1,2,3,5,8,9
//> 11 2 0
//> 5 banana
//> left 1
//> right r
//> 2 1 0
//> nothing
//trap: index out of bounds at line 98
