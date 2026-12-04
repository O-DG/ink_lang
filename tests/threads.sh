#!/bin/sh
# Tests threads and channels beyond tests/cases/threads.ink: a stress program built
# normally and with the collector running before every allocation (INK_GC_STRESS),
# a panic inside a thread, and the refusal of threads for --target=wasm / js.
# With TSAN=1 (Linux, GCC or clang) the stress program also runs under ThreadSanitizer.
#
#   CC="zig cc" sh tests/threads.sh      exit status: 0 ok, 1 failed
cd "$(dirname "$0")/.."
CC="${CC:-cc}"
LIBS="-lm -pthread"
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) LIBS="" ;; esac
INK="${INK:-$(pwd)/build/ink}"
TMP="${TMPDIR:-/tmp}/ink-threads-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
fail=0
bad() { echo "FAIL threads: $1"; fail=1; }

# NATIVE=1: the same programs from the native back end (threads: compiler/xthr.ink and lib/native.ink)
if [ "${NATIVE:-0}" = 1 ]; then
  E=""
  case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) E=".exe" ;; esac
  nb() { "$INK" build "tests/threads/$1.ink" --target=native $3 -o "$TMP/$2$E" > "$TMP/b.log" 2>&1 || { bad "native build $1"; head -3 "$TMP/b.log"; }; }
  nb stress stress_normal ""
  nb stress stress_gc "--gc-stress"
  for mode in normal gc; do
    got=$("$TMP/stress_$mode$E" 2> "$TMP/err.txt" | tr -d '\r')
    [ "$got" = "962400 962400" ] || { bad "native stress ($mode): got '$got'"; head -3 "$TMP/err.txt"; }
  done
  nb panic panic ""
  "$TMP/panic$E" > "$TMP/out.txt" 2> "$TMP/err.txt"; st=$?
  if [ "$st" -ne 3 ] || ! grep -q "stopped in a thread" "$TMP/err.txt" || grep -q "not reached" "$TMP/out.txt"; then bad "native panic in a thread: status $st, $(head -1 "$TMP/err.txt")"; fi
  nb handles handles ""
  got=$(cd "$TMP" && "./handles$E" 2> "$TMP/err.txt" | tr -d '\r' | tr '\n' ' ')
  [ "$got" = "kept 5 " ] || { bad "native handles: got '$got'"; head -3 "$TMP/err.txt"; }
  nb self_wait self ""
  "$TMP/self$E" > "$TMP/out.txt" 2> "$TMP/err.txt"; st=$?
  if [ "$st" -ne 3 ] || ! grep -q "cannot wait for itself" "$TMP/err.txt"; then bad "native self wait: status $st, $(head -1 "$TMP/err.txt")"; fi
  if [ "$fail" -eq 0 ]; then echo "threads (native): ok"; fi
  exit $fail
fi

"$INK" build tests/threads/stress.ink -o "$TMP/stress.c" > "$TMP/b.log" 2>&1 || { bad "build"; head -5 "$TMP/b.log"; }
want="962400 962400"
for mode in normal stress; do
  flags="-O1"
  if [ "$mode" = stress ]; then flags="-O1 -DINK_GC_STRESS"; fi
  if $CC $flags -ffp-contract=off -o "$TMP/stress_$mode" "$TMP/stress.c" $LIBS > "$TMP/cc.log" 2>&1; then
    got=$("$TMP/stress_$mode" 2> "$TMP/err.txt" | tr -d '\r')
    [ "$got" = "$want" ] || { bad "stress ($mode): got '$got'"; head -3 "$TMP/err.txt"; }
  else
    bad "C compiler ($mode)"; grep error "$TMP/cc.log" | head -5
  fi
done

if [ "${TSAN:-0}" = 1 ]; then
  # some kernels' address-space randomisation stops ThreadSanitizer at start-up: run without it if possible
  R=""
  if setarch "$(uname -m)" -R true 2>/dev/null; then R="setarch $(uname -m) -R"; fi
  if $CC -O1 -g -fsanitize=thread -ffp-contract=off -o "$TMP/stress_tsan" "$TMP/stress.c" $LIBS > "$TMP/cc.log" 2>&1; then
    got=$($R "$TMP/stress_tsan" 2> "$TMP/tsan.txt" | tr -d '\r')
    if [ "$got" != "$want" ] || grep -q "ThreadSanitizer" "$TMP/tsan.txt"; then bad "ThreadSanitizer"; grep -A12 "WARNING" "$TMP/tsan.txt" | head -30; else echo "threads: ThreadSanitizer ok"; fi
  else
    bad "C compiler (tsan)"; grep error "$TMP/cc.log" | head -5
  fi
fi

"$INK" build tests/threads/panic.ink -o "$TMP/panic.c" > "$TMP/b.log" 2>&1 && $CC -O1 -o "$TMP/panic" "$TMP/panic.c" $LIBS > "$TMP/cc.log" 2>&1 || bad "panic build"
"$TMP/panic" > "$TMP/out.txt" 2> "$TMP/err.txt"; st=$?
if [ "$st" -ne 3 ] || ! grep -q "stopped in a thread" "$TMP/err.txt" || grep -q "not reached" "$TMP/out.txt"; then bad "panic in a thread: status $st, $(head -1 "$TMP/err.txt")"; fi

# handles of the process shared by threads; a thread waiting for itself
"$INK" build tests/threads/handles.ink -o "$TMP/handles.c" > "$TMP/b.log" 2>&1 && $CC -O1 -o "$TMP/handles" "$TMP/handles.c" $LIBS > "$TMP/cc.log" 2>&1 || bad "handles build"
got=$(cd "$TMP" && ./handles 2> "$TMP/err.txt" | tr -d '' | tr '
' ' ')
[ "$got" = "kept 5 " ] || { bad "handles: got '$got'"; head -3 "$TMP/err.txt"; }
"$INK" build tests/threads/self_wait.ink -o "$TMP/self.c" > "$TMP/b.log" 2>&1 && $CC -O1 -o "$TMP/self" "$TMP/self.c" $LIBS > "$TMP/cc.log" 2>&1 || bad "self_wait build"
"$TMP/self" > "$TMP/out.txt" 2> "$TMP/err.txt"; st=$?
if [ "$st" -ne 3 ] || ! grep -q "cannot wait for itself" "$TMP/err.txt"; then bad "self wait: status $st, $(head -1 "$TMP/err.txt")"; fi

for target in wasm js; do
  if "$INK" build tests/cases/threads.ink --target=$target -o "$TMP/x.$target" > "$TMP/t.log" 2>&1 || ! grep -q "E0402" "$TMP/t.log"; then bad "--target=$target was not refused"; fi
done

if [ "$fail" -eq 0 ]; then echo "threads: ok"; fi
exit $fail
