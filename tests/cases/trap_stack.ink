fn deep(n: Int) -> Int { return deep(n + 1) + 1 }
fn main() uses io { print(Str(deep(0))) }
//trap: stack overflow (recursion too deep)
