// The same file under two different module names: g here, geom in lib/alias_frame.ink.
import "lib/alias_geom.ink" as g
import "lib/alias_frame.ink" as fr
fn main() uses io {
  let b = g.Box(w: 3, h: 2)
  print(Str(g.area(b)) + " " + Str(fr.frame(b)) + " " + Str(g.UNIT))
  match fr.side() {
    g.Side.Left { print("left") }
    g.Side.Right { print("right") }
  }
}
//> 6 22 8
//> right
