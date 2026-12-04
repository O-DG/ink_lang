struct Box { w: Int, h: Int }
const UNIT: Int = 8
fn contains(b: Box, x: Int) -> Bool { return x < b.w }
fn area(b: Box) -> Int { return b.w * b.h }
