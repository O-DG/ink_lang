import "lib/stdnames_mod.ink" as geom
// a module may define functions named like standard ones
fn main() uses io {
  let b = geom.Box(w: 3, h: 2)
  print(Str(geom.contains(b, 1)) + " " + Str(contains("abc", "b")) + " " + Str(geom.area(b)) + " " + Str(geom.UNIT))
}
//> true true 6 8
