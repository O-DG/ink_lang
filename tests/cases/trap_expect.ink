// expect_* pass silently when the values agree and stop with both values when they differ.
fn main() uses io {
  expect_int(2 + 2, 4, "sum")
  expect_str("a" + "b", "ab", "text")
  expect_bool(1 < 2, true, "order")
  expect_float(0.1 + 0.2, 0.3, 0.000001, "close")
  print("all equal")
  expect_int(len("abc"), 4, "length")
}
//> all equal
//trap: panic at line 8: length: expected 4, got 3
