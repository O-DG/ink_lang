// A module may not redeclare built-ins either.
import "lib/builtins.ink" as sh
fn main() { }
// (the diagnostics are reported in lib/builtins.ink)
//! E0201@1
//! E0201@2
//! E0201@3
