fn main() uses io {
  print(Str(1.5))
  print(Str(0.1 + 0.2))
  print(Str(1.0 / 3.0))
  print(Str(100.0))
  print(Str(1e21))
  print(Str(1.5e300))
  print(Str(0.000001))
  print(Str(0.0000001))
  print(Str(-2.5))
  print(Str(0.0))
  print(Str(-0.0))
  print(Str(1.0 / 0.0))
  print(Str(-1.0 / 0.0))
  print(Str(0.0 / 0.0))
  print(Str(sqrt(2.0)))
  print(Str(floor(2.7)))
  print(Str(ceil(2.1)))
  print(Str(Float(7) / 2.0))
  print(Str(Int(3.99)))
  print(Str(Int(-3.99)))
  print(Str(3.14159))
  print(Str(123456789.125))
  print(Str(5e-324))
  print(Str(1.7976931348623157e308))
  print(Str(1.0 < 2.0))
  print(Str(2.0 * 3.0 - 1.0))
}
//> 1.5
//> 0.30000000000000004
//> 0.3333333333333333
//> 100.0
//> 1e21
//> 1.5e300
//> 0.000001
//> 1e-7
//> -2.5
//> 0.0
//> -0.0
//> inf
//> -inf
//> nan
//> 1.4142135623730951
//> 2.0
//> 3.0
//> 3.5
//> 3
//> -3
//> 3.14159
//> 123456789.125
//> 5e-324
//> 1.7976931348623157e308
//> true
//> 5.0
