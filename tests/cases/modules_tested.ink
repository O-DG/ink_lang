// A file whose tests rely on inferred effects can be imported as a module.
import "lib/tested.ink" as lib

fn main() { print(Str(lib.double(4))) }
//> 8
