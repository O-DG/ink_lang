import "alias_geom.ink" as geom
// this file calls the module geom
fn frame(b: geom.Box) -> Int { return geom.area(b) + 2 * geom.UNIT }
fn side() -> geom.Side { return geom.Side.Right }
