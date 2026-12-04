struct Box { w: Int, h: Int }
const UNIT: Int = 8
enum Side { Left, Right }
fn area(b: Box) -> Int { return b.w * b.h }
