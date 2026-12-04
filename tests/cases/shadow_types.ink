// A program may define types named like standard ones (Map, Device, ProcResult):
// the standard library keeps using its own.
struct Map { name: Str, tiles: [Int] }

enum Device { Keyboard, Screen(Int) }

struct ProcResult { ok: Bool }

struct IntMap<T> { only: T }

fn describe(d: Device) -> Str {
  match d {
    Device.Keyboard { return "keyboard" }
    Device.Screen(w) { return "screen " + Str(w) }
  }
}

fn main() uses io {
  let m = Map(name: "level 1", tiles: [1, 2, 3])
  let r = ProcResult(ok: true)
  let im = IntMap(only: 2.5)
  print(m.name + " " + Str(len(m.tiles)) + " " + describe(Device.Screen(80)) + " " + Str(r.ok) + " " + Str(im.only))
  // standard functions that use the standard Map internally still work
  let words = split("b a c", " ")
  sort_strs(words)
  print(join(words, "") + " " + fmt_float(1.5, 1))
}
//> level 1 3 screen 80 true 2.5
//> abc 1.5
