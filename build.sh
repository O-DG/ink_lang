#!/bin/sh
# Builds the Ink compiler.
#
#   ./build.sh                     build ./build/ink
#   INK_SEED=/path/to/ink ./build.sh   start from this Ink compiler (no C compiler needed)
#   CC="zig cc" ./build.sh         start from bootstrap/ink.c with this C compiler
#   ./build.sh --update-bootstrap  also refresh bootstrap/ink.c from the current sources
#
# Two ways to start, both ending in a compiler that reproduces itself exactly:
#
# - From an Ink compiler (the seed): on x86-64 Windows and x86-64 or ARM64 Linux, if INK_SEED names
#   one, or `ink` is on the PATH and CC is not set. The seed compiles the compiler's
#   sources with the native back end; the result compiles them again, and again,
#   until two rounds give the same executable. No C compiler, assembler or linker.
# - From bootstrap/ink.c (the compiler compiled to C) with a C compiler: everywhere
#   else, or when CC is set. The C compiler builds a first compiler, which compiles
#   the sources until they reproduce themselves.
set -e
cd "$(dirname "$0")"
mkdir -p build
EXE=""
NATIVE_OS=""
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) EXE=".exe"; NATIVE_OS="windows" ;;
  Linux*) case "$(uname -m 2>/dev/null)" in x86_64|aarch64|arm64) NATIVE_OS="linux" ;; esac ;;
esac
# on Windows the executables are build/ink.exe (older builds left extensionless files behind)
if [ -n "$EXE" ]; then rm -f build/ink build/ink0; fi

SEED="${INK_SEED:-}"
if [ -z "$SEED" ] && [ -z "$CC" ] && [ -n "$NATIVE_OS" ] && command -v ink > /dev/null 2>&1; then
  SEED=$(command -v ink)
fi

if [ -n "$SEED" ] && [ -n "$NATIVE_OS" ]; then
  echo "[1] the compiler from the current sources, by the seed $SEED ($("$SEED" version | tr -d '\r'))"
  "$SEED" build compiler/main.ink --target=native --os="$NATIVE_OS" --no-sandbox -o "build/stage1$EXE" > /dev/null
  echo "[2] again, by that compiler"
  "./build/stage1$EXE" build compiler/main.ink --target=native --os="$NATIVE_OS" --no-sandbox -o "build/stage2$EXE" > /dev/null
  echo "[3] again: it must reproduce itself"
  "./build/stage2$EXE" build compiler/main.ink --target=native --os="$NATIVE_OS" --no-sandbox -o "build/stage3$EXE" > /dev/null
  if ! cmp -s "build/stage2$EXE" "build/stage3$EXE"; then
    echo "error: the compiler does not reproduce itself (build/stage2 and build/stage3 differ)" >&2
    exit 1
  fi
  cp "build/stage3$EXE" "build/ink$EXE"
  chmod +x "build/ink$EXE" 2> /dev/null || true
  rm -f "build/stage1$EXE" "build/stage2$EXE" "build/stage3$EXE"
  # the compiler as C (for systems without the native back end, and for bootstrap/ink.c)
  ./build/ink build compiler/main.ink -o build/ink.c > /dev/null
  echo "ok: build/ink reproduces itself ($(./build/ink version)), built without a C compiler"
else
  CC="${CC:-cc}"
  CFLAGS="${CFLAGS:--O2} -ffp-contract=off -DINK_NO_SANDBOX"
  LIBS="-lm"
  # The compiler recurses over the syntax tree (at most 256 levels deep, see E0101);
  # give it room: 16 MiB of stack on Windows (default 1 MiB), 6 of the usual 8 MiB elsewhere.
  if [ -n "$EXE" ]; then
    LIBS="-Wl,--stack,16777216"; CFLAGS="$CFLAGS -DINK_STACK_LIMIT=12582912"
  else
    CFLAGS="$CFLAGS -DINK_STACK_LIMIT=6291456"
  fi
  echo "[1] bootstrap compiler from bootstrap/ink.c"
  $CC $CFLAGS -o build/ink0$EXE bootstrap/ink.c $LIBS
  ./build/ink0 build compiler/main.ink -o build/gen1.c >/dev/null
  echo "[2] compiler built from the current sources"
  $CC $CFLAGS -o build/ink$EXE build/gen1.c $LIBS
  ./build/ink build compiler/main.ink -o build/gen2.c >/dev/null
  if cmp -s build/gen1.c build/gen2.c; then
    cp build/gen2.c build/ink.c
  else
    echo "[3] sources changed since the bootstrap: one more round"
    $CC $CFLAGS -o build/ink$EXE build/gen2.c $LIBS
    ./build/ink build compiler/main.ink -o build/gen3.c >/dev/null
    if ! cmp -s build/gen2.c build/gen3.c; then
      echo "error: the compiler does not reproduce itself (build/gen2.c and build/gen3.c differ)" >&2
      exit 1
    fi
    cp build/gen3.c build/ink.c
  fi
  echo "ok: build/ink reproduces itself ($(./build/ink version))"
fi
# the compiler as a WebAssembly module: used by the browser playground, and runs on any WASI host
./build/ink build compiler/main.ink --target=wasm -o playground/ink.wasm >/dev/null
if [ "$1" = "--update-bootstrap" ]; then
  cp build/ink.c bootstrap/ink.c
  echo "bootstrap/ink.c updated"
elif ! cmp -s build/ink.c bootstrap/ink.c; then
  echo "note: bootstrap/ink.c is older than the sources; run ./build.sh --update-bootstrap to refresh it"
fi
