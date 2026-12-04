fn double(x: Int) -> Int { return x * 2 }

fn test_double() {
  print("testing double")
  expect_int(double(2), 4, "double")
}
