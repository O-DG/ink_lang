// Imported by tests/cases/modules.ink. Imports util.ink, which imports this file back.
import "util.ink"

struct Vec { x: Int, y: Int }

const ORIGIN_NAME: Str = "origin"

fn dot(a: Vec, b: Vec) -> Int { return a.x * b.x + a.y * b.y }

fn describe(v: Vec) -> Str { return bracket(Str(v.x) + ", " + Str(v.y)) }

fn checked_div(a: Int, b: Int) -> Int { return a / b }
