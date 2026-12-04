struct A_very_long_structure_name_number_one_for_testing_instance_names { v: Int }
struct A_very_long_structure_name_number_two_for_testing_instance_names { v: Int }
struct T6<A, B, C, D, E, F> { a: A, b: B, c: C, d: D, e: E, f: F }
fn main() uses io {
  let x = A_very_long_structure_name_number_one_for_testing_instance_names(v: 1)
  let y = A_very_long_structure_name_number_two_for_testing_instance_names(v: 2)
  let t = T6(a: x, b: y, c: x, d: y, e: x, f: y)
  let u = T6(a: t, b: t, c: t, d: t, e: t, f: t)
  print(Str(u.f.b.v) + " I ❤️ Ink 1️⃣ 👨‍👩‍👧 한글")
}
//> 2 I ❤️ Ink 1️⃣ 👨‍👩‍👧 한글
