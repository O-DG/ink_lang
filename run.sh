#!/bin/sh
# Compiles an Ink program and runs it, in one step. Needs ./build/ink (see
# build.sh) and either a C compiler or wasmtime; nothing else.
#
#   ./run.sh app.ink [arguments for the program...]
#   CC="zig cc" ./run.sh app.ink
#   INK_RUN=wasm ./run.sh app.ink          run the WebAssembly build on wasmtime
#                                          (WASMTIME=/path/to/wasmtime if it is not on PATH)
#
# Exit status: the program's own status (3 for a runtime error), 1 if the
# program does not compile, 2 for usage errors.
ROOT=$(cd "$(dirname "$0")" && pwd)
INK="$ROOT/build/ink"
if [ $# -lt 1 ]; then echo "usage: run.sh file.ink [arguments...]" >&2; exit 2; fi
if [ ! -x "$INK" ] && [ ! -x "$INK.exe" ]; then echo "error: $INK not found; run ./build.sh first" >&2; exit 2; fi
SRC=$1; shift
TMP="${TMPDIR:-/tmp}/ink-run-$$"
mkdir -p "$TMP" || exit 2
trap 'rm -rf "$TMP"' EXIT

if [ "${INK_RUN:-native}" = "wasm" ]; then
  "$INK" build "$SRC" --target=wasm -o "$TMP/program.wasm" > "$TMP/build.log" || { cat "$TMP/build.log"; exit 1; }
  "${WASMTIME:-wasmtime}" run -W gc=y -W function-references=y --dir . "$TMP/program.wasm" "$@"
  exit $?
fi

CC="${CC:-cc}"
LIBS="-lm"
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS="-lws2_32" ;; esac # sockets, for programs that use net
"$INK" build "$SRC" -o "$TMP/program.c" > "$TMP/build.log" || { cat "$TMP/build.log"; exit 1; }
if ! $CC ${CFLAGS:--O1} -ffp-contract=off -o "$TMP/program" "$TMP/program.c" $LIBS > "$TMP/cc.log" 2>&1; then
  echo "error: the C compiler ($CC) failed:" >&2; grep -i error "$TMP/cc.log" | head -5 >&2; exit 2
fi
"$TMP/program" "$@"
