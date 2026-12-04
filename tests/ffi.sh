#!/bin/sh
# Tests the `ffi` effect (calling C functions of shared libraries).
# Needs ./build/ink and a C compiler.
#
#   CC="zig cc" tests/ffi.sh      exit status: 0 ok, 1 failed
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
LIBS="-lm -ldl"
EXE=""
LIBC="libc.so.6"
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) LIBS=""; EXE=".exe"; LIBC="msvcrt.dll" ;;
  Darwin*) LIBS=""; LIBC="libSystem.B.dylib" ;;
esac
TMP="${TMPDIR:-/tmp}/ink-ffi-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
fail=0

if [ "${NATIVE:-0}" = 1 ]; then
  # the native back end (lib/native.ink; on Linux the program is linked dynamically for dlopen)
  "${INK:-./build/ink}" build tests/ffi/calls.ink --target=native -o "$TMP/calls$EXE" > /dev/null || { echo "ffi: native build failed"; exit 1; }
else
./build/ink build tests/ffi/calls.ink -o "$TMP/calls.c" > /dev/null || { echo "ffi: ink build failed"; exit 1; }
$CC -O1 -ffp-contract=off -o "$TMP/calls$EXE" "$TMP/calls.c" $LIBS > "$TMP/cc.log" 2>&1 || { echo "ffi: C compiler failed"; grep -i error "$TMP/cc.log" | head -5; exit 1; }
fi

# an empty INK_ALLOW_FFI allows nothing; without the variable there is no restriction
(unset INK_ALLOW_FFI; "$TMP/calls$EXE" "$LIBC") 2>&1 | tr -d '\r' > "$TMP/free.txt"
if ! grep -q "^abs: 42" "$TMP/free.txt"; then echo "ffi: the C library must load without INK_ALLOW_FFI"; head -3 "$TMP/free.txt"; fail=1; fi
(INK_ALLOW_FFI=""; export INK_ALLOW_FFI; "$TMP/calls$EXE" "$LIBC") 2>&1 | tr -d '\r' > "$TMP/denied.txt"
if ! grep -q "^open: ffi_open: '$LIBC': not allowed" "$TMP/denied.txt" || [ "$(wc -l < "$TMP/denied.txt")" -ne 1 ]; then echo "ffi: a library loaded with an empty INK_ALLOW_FFI"; head -3 "$TMP/denied.txt"; fail=1; fi

INK_ALLOW_FFI="other,$LIBC" "$TMP/calls$EXE" "$LIBC" unlisted-library 2>&1 | tr -d '\r' | sed "s|$LIBC|LIBC|g" > "$TMP/got.txt"
if ! cmp -s tests/ffi/expected.txt "$TMP/got.txt"; then echo "ffi: output differs"; diff tests/ffi/expected.txt "$TMP/got.txt" | head -10; fail=1; fi
INK_ALLOW_FFI="*" "$TMP/calls$EXE" ink-no-such-library 2>&1 | tr -d '\r' > "$TMP/missing.txt"
if ! grep -q "^open: ffi_open: 'ink-no-such-library': not found" "$TMP/missing.txt"; then echo "ffi: a missing library must be an error"; fail=1; fi

if [ "${NATIVE:-0}" = 1 ]; then
  [ "$fail" -eq 0 ] && echo "ffi (native): ok"
  exit $fail
fi
# programs without `ffi` contain no loader; the other targets accept the code
./build/ink build tests/cases/arith.ink -o "$TMP/plain.c" > /dev/null
if grep -q '^#define INK_USE_FFI' "$TMP/plain.c"; then echo "ffi: loader enabled in a program without ffi"; fail=1; fi
for target in wasm js; do
  if ! ./build/ink build tests/ffi/calls.ink --target=$target -o "$TMP/x.out" > "$TMP/t.log" 2>&1; then echo "ffi: calls.ink must build for --target=$target"; head -3 "$TMP/t.log"; fail=1; fi
done
if [ -n "$WASMTIME" ]; then
  ./build/ink build tests/ffi/calls.ink --target=wasm -o "$TMP/calls.wasm" > /dev/null
  if ! "$WASMTIME" run -W gc=y -W function-references=y "$TMP/calls.wasm" x 2>&1 | grep -q 'foreign functions are not available here'; then echo "ffi: WebAssembly must report that foreign functions are not available"; fail=1; fi
fi

[ "$fail" -eq 0 ] && echo "ffi: ok"
exit $fail
