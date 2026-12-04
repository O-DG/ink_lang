// Calls C functions of the system's C library. Usage: calls <library> [<library that must be refused>]
fn main() uses io, env, ffi {
  let a = args()
  if len(a) < 2 {
    eprint("usage: calls <library>")
    exit(2)
  }
  if len(a) > 2 {
    match ffi_open(a[2]) {
      ok(_) { print("refused: no") }
      err(e) { print("refused: " + e) }
    }
  }
  match ffi_open(a[1]) {
    err(e) { print("open: " + e) }
    ok(lib) {
      // int abs(int)
      match ffi_call(lib, "abs", [-42]) {
        ok(v) { print("abs: " + Str(ffi_int32(v))) }
        err(e) { print("abs: " + e) }
      }
      // size_t strlen(const char*) and char* strchr(const char*, int) on memory we own
      let buf = unwrap(ffi_alloc(64))
      ffi_write(buf, "hello, foreign world")
      print("strlen: " + Str(unwrap(ffi_call(lib, "strlen", [buf]))))
      let comma = unwrap(ffi_call(lib, "strchr", [buf, ',']))
      print("strchr: offset " + Str(comma - buf) + " rest [" + ffi_read(comma, 9) + "]")
      // void* memset(void*, int, size_t): C writes into our memory
      let _ = unwrap(ffi_call(lib, "memset", [buf, 'z', 5]))
      print("memset: [" + ffi_read(buf, 12) + "]")
      // int atoi(const char*) with a negative result, and 8 arguments are accepted
      ffi_write(buf, "-2026\x00")
      print("atoi: " + Str(ffi_int32(unwrap(ffi_call(lib, "atoi", [buf])))))
      print("extra arguments: " + Str(ffi_int32(unwrap(ffi_call(lib, "abs", [-7, 0, 0, 0, 0, 0, 0, 0])))))
      // integers in foreign memory, little-endian
      ffi_put(buf, 4, 305419896)
      ffi_put(buf + 4, 2, 65535)
      ffi_put(buf + 8, 8, -2)
      print("put/get: " + Str(ffi_get(buf, 4)) + " " + Str(ffi_get(buf, 1)) + " " + Str(ffi_get(buf + 4, 2)) + " " + Str(ffi_get(buf + 8, 8)) + " " + Str(ffi_get(buf + 8, 4)) + " " + Str(ffi_uint32(-1)))
      ffi_free(buf)
      // borrowed memory: freed when the function value returns, with a value or an error
      let n = ffi_with(16, fn(m: Int) -> Int! uses ffi {
        ffi_write(m, "borrowed\x00")
        return ffi_call(lib, "strlen", [m])
      })
      let failed: Int! = ffi_with(16, fn(m: Int) -> Int! uses ffi {
        let v = try ffi_call(lib, "ink_no_such_function", [m])
        return ok(v)
      })
      var failure = "no error"
      match failed {
        ok(_) { }
        err(e) { failure = e }
      }
      print("with: " + Str(unwrap(n)) + " / " + failure)
      match ffi_call(lib, "ink_no_such_function", [1]) {
        ok(_) { print("missing: called") }
        err(e) { print("missing: " + e) }
      }
      match ffi_call(lib, "abs", [1, 2, 3, 4, 5, 6, 7, 8, 9]) {
        ok(_) { print("nine: called") }
        err(e) { print("nine: " + e) }
      }
      print("int32: " + Str(ffi_int32(4294967295)) + " " + Str(ffi_int32(2147483647)) + " " + Str(ffi_int32(-1)))
    }
  }
}
