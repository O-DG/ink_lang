// The module's own map_get / map_new do not take the place of the standard ones in its map syntax.
import "lib/own_map_get.ink" as mm

fn main() { print(Str(mm.total())) }
//> 1150
