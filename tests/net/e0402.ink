// The network is reachable only through an anonymous function and a function
// value: building for WebAssembly or JavaScript must still report E0402.
fn main() uses io {
  let f = fn() uses net { let _ = net_connect("127.0.0.1", 1, 100) }
  let g = net_close
  print("x")
}
