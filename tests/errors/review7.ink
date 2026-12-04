// Reserved names and the no-shadowing rule also hold inside a module
// (the diagnostics are reported in lib/rev7.ink).
import "lib/rev7.ink" as m
fn main() { }
//! E0206@1
//! E0206@2
//! E0206@3
//! E0201@4
//! E0202@8
//! E0202@9
//! E0307@12
