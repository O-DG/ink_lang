// Float math and parse_float: results are bit-identical on every back end.
fn show(name: Str, x: Float) uses io { print(name + " " + Str(x)) }

fn pf(s: Str) -> Str {
  match parse_float(s) {
    some(v) { return Str(v) }
    none { return "none" }
  }
}

fn main() uses io {
  let pi = 3.141592653589793
  show("sin 1", sin(1.0))
  show("sin pi", sin(pi))
  show("sin 1e22", sin(1e22))
  show("sin -0", sin(-0.0))
  show("cos 1", cos(1.0))
  show("cos pi/2", cos(pi / 2.0))
  show("cos 1e300", cos(1e300))
  show("tan 1", tan(1.0))
  show("tan pi/4", tan(pi / 4.0))
  show("tan 1e10", tan(1e10))
  show("sin inf", sin(1.0 / 0.0))
  show("atan 1", atan(1.0))
  show("atan -1e30", atan(-1e30))
  show("atan2 1 -1", atan2(1.0, -1.0))
  show("atan2 -0 -1", atan2(-0.0, -1.0))
  show("atan2 0 0", atan2(0.0, 0.0))
  show("asin 0.5", asin(0.5))
  show("asin 1", asin(1.0))
  show("asin 2", asin(2.0))
  show("acos 0.5", acos(0.5))
  show("acos -1", acos(-1.0))
  show("exp 1", exp(1.0))
  show("exp -1", exp(-1.0))
  show("exp 710", exp(710.0))
  show("exp -745", exp(-745.0))
  show("exp -746", exp(-746.0))
  show("ln 2", ln(2.0))
  show("ln 0", ln(0.0))
  show("ln -1", ln(-1.0))
  show("ln 5e-324", ln(5e-324))
  show("log2 8", log2(8.0))
  show("log2 1e-300", log2(1e-300))
  show("log10 1000", log10(1000.0))
  show("log10 2", log10(2.0))
  show("pow 2 10", pow(2.0, 10.0))
  show("pow 2 0.5", pow(2.0, 0.5))
  show("pow 10 -3", pow(10.0, -3.0))
  show("pow -8 1/3", pow(-8.0, 1.0 / 3.0))
  show("pow -2 3", pow(-2.0, 3.0))
  show("pow 0 -1", pow(0.0, -1.0))
  show("pow 1.5 1000", pow(1.5, 1000.0))
  show("pow 1.5 2000", pow(1.5, 2000.0))
  show("pow 2 -1074", pow(2.0, -1074.0))
  show("pow nan 0", pow(0.0 / 0.0, 0.0))
  show("fabs", fabs(-2.5))
  show("fabs -0", fabs(-0.0))
  show("fmin", fmin(1.5, -2.5))
  show("fmin nan", fmin(0.0 / 0.0, 3.0))
  show("fmax", fmax(1.5, -2.5))
  show("fmax zeros", fmax(-0.0, 0.0))
  show("round 2.5", round(2.5))
  show("round -2.5", round(-2.5))
  show("round 0.49999999999999994", round(0.49999999999999994))
  show("round 2.4", round(2.4))
  show("trunc 2.7", trunc(2.7))
  show("trunc -2.7", trunc(-2.7))
  print(pf("3.14"))
  print(pf("-0.5e-3"))
  print(pf(".5"))
  print(pf("5."))
  print(pf("1e400"))
  print(pf("2.4703282292062328e-324"))
  print(pf("9007199254740993"))
  print(pf("0.1"))
  print(pf("-0"))
  print(pf("inf"))
  print(pf("-inf"))
  print(pf("nan"))
  print(pf(""))
  print(pf("1e"))
  print(pf("1.2.3"))
  print(pf("+1"))
  print(pf(" 1"))
  print(pf("abc"))
  // Str and parse_float are inverses
  var x = 0.1
  var same = true
  for i in 0..200 {
    x = x * 1.37 + 0.011
    if unwrap(parse_float(Str(x))) != x { same = false }
    if unwrap(parse_float(Str(1.0 / x))) != 1.0 / x { same = false }
  }
  print(Str(same))
}
//> sin 1 0.8414709848078965
//> sin pi 1.2246467991473532e-16
//> sin 1e22 -0.8522008497671888
//> sin -0 -0.0
//> cos 1 0.5403023058681398
//> cos pi/2 6.123233995736766e-17
//> cos 1e300 -0.5753861119575491
//> tan 1 1.5574077246549023
//> tan pi/4 0.9999999999999999
//> tan 1e10 -0.5583496378112418
//> sin inf nan
//> atan 1 0.7853981633974483
//> atan -1e30 -1.5707963267948966
//> atan2 1 -1 2.356194490192345
//> atan2 -0 -1 -3.141592653589793
//> atan2 0 0 0.0
//> asin 0.5 0.5235987755982989
//> asin 1 1.5707963267948966
//> asin 2 nan
//> acos 0.5 1.0471975511965979
//> acos -1 3.141592653589793
//> exp 1 2.7182818284590455
//> exp -1 0.36787944117144233
//> exp 710 inf
//> exp -745 5e-324
//> exp -746 0.0
//> ln 2 0.6931471805599453
//> ln 0 -inf
//> ln -1 nan
//> ln 5e-324 -744.4400719213812
//> log2 8 3.0
//> log2 1e-300 -996.5784284662087
//> log10 1000 3.0
//> log10 2 0.3010299956639812
//> pow 2 10 1024.0
//> pow 2 0.5 1.4142135623730951
//> pow 10 -3 0.001
//> pow -8 1/3 nan
//> pow -2 3 -8.0
//> pow 0 -1 inf
//> pow 1.5 1000 1.2338405969061735e176
//> pow 1.5 2000 inf
//> pow 2 -1074 5e-324
//> pow nan 0 1.0
//> fabs 2.5
//> fabs -0 0.0
//> fmin -2.5
//> fmin nan 3.0
//> fmax 1.5
//> fmax zeros 0.0
//> round 2.5 3.0
//> round -2.5 -3.0
//> round 0.49999999999999994 0.0
//> round 2.4 2.0
//> trunc 2.7 2.0
//> trunc -2.7 -2.0
//> 3.14
//> -0.0005
//> 0.5
//> 5.0
//> inf
//> 5e-324
//> 9007199254740992.0
//> 0.1
//> -0.0
//> inf
//> -inf
//> nan
//> none
//> none
//> none
//> none
//> none
//> none
//> true
