// memory_bytes / memory_peak_bytes: none where the host manages memory, otherwise
// they grow with what the program holds and the peak never goes down.
fn main() uses io, env {
  match memory_bytes() {
    none { print("not available") }
    some(before) {
      let rows: [Str] = []
      for i in 0..20000 { push(rows, "row number " + Str(i)) }
      let held = unwrap(memory_bytes())
      let peak = unwrap(memory_peak_bytes())
      print(Str(before >= 0) + " " + Str(held - before > 400000) + " " + Str(peak >= held) + " " + Str(len(rows)))
    }
  }
}
