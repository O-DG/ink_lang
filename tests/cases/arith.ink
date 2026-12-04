fn main() uses io {
  print(Str(1 + 2 * 3))
  print(Str((1 + 2) * 3))
  print(Str(7 / 2))
  print(Str(-7 / 2))
  print(Str(7 % 3))
  print(Str(-7 % 3))
  print(Str(1 << 10))
  print(Str(-16 >> 2))
  print(Str(6 & 3))
  print(Str(6 | 3))
  print(Str(6 ^ 3))
  print(Str(9223372036854775807))
  print(Str(-9223372036854775808))
  print(Str(9223372036854775807 +% 1))
  print(Str(0x7fff_ffff))
  print(Str(0b1010))
  print(Str(3000000000 * 3000000000))
  print(Str(-3037000499 * 3037000499))
  let x = 5
  print(Str(-x))
  print(Str(x & 1 == 1))
  print(Str(1 < 2 && 2 < 3 || false))
  print(Str(!true))
  print(Str(min(3, 9) + max(3, 9) + abs(-4)))
}
//> 7
//> 9
//> 3
//> -3
//> 1
//> -1
//> 1024
//> -4
//> 2
//> 7
//> 5
//> 9223372036854775807
//> -9223372036854775808
//> -9223372036854775808
//> 2147483647
//> 10
//> 9000000000000000000
//> -9223372030926249001
//> -5
//> true
//> true
//> false
//> 16
