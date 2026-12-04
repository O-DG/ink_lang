#!/bin/sh
# Runs the native tests with AddressSanitizer and UndefinedBehaviorSanitizer (Linux, GCC or clang),
# and lets the compiler compile itself under them. Usage, after ./build.sh:
#   sh tests/sanitize.sh            (uses gcc; CC=clang sh tests/sanitize.sh for clang)
# Any sanitizer report, failing test or differing self-compile makes the script exit 1.
set -u
cd "$(dirname "$0")/.."
CC="${CC:-gcc}"
SAN="$CC -fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize-recover=undefined -g"
export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0}"
export UBSAN_OPTIONS="${UBSAN_OPTIONS:-print_stacktrace=1}"
# Some kernels' address-space randomisation stops older ASan at start-up: run without it if possible.
R=""
if setarch "$(uname -m)" -R true 2>/dev/null; then R="setarch $(uname -m) -R"; fi
TMP="${TMPDIR:-/tmp}/ink-san-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
fail=0
reported() { grep -q "AddressSanitizer\|LeakSanitizer\|runtime error:" "$1"; }

for t in run proc net ffi; do
  if [ "$t" = run ]; then
    $R env CC="$SAN" CFLAGS="-O1 -ffp-contract=off" sh tests/run.sh > "$TMP/$t.log" 2>&1; st=$?
  else
    $R env CC="$SAN" sh "tests/$t.sh" > "$TMP/$t.log" 2>&1; st=$?
  fi
  if [ "$st" -ne 0 ] || reported "$TMP/$t.log"; then
    echo "sanitize: tests/$t.sh failed or reported (status $st):"; grep -n "AddressSanitizer\|runtime error:\|FAIL" "$TMP/$t.log" | head -10; fail=1
  else
    echo "sanitize: tests/$t.sh ok"
  fi
done

# The compiler under the sanitizers, compiling itself: same output as the normal build.
if [ -f build/gen2.c ]; then src=build/gen2.c; else src=build/gen1.c; fi
$SAN -O1 -ffp-contract=off -DINK_NO_SANDBOX -DINK_STACK_LIMIT=6291456 -o "$TMP/ink_san" "$src" > "$TMP/cc.log" 2>&1 || { echo "sanitize: building the compiler failed"; head -5 "$TMP/cc.log"; exit 1; }
$R "$TMP/ink_san" build compiler/main.ink -o "$TMP/self.c" > "$TMP/self.log" 2>&1; st=$?
if [ "$st" -ne 0 ] || reported "$TMP/self.log" || ! cmp -s "$TMP/self.c" "$src"; then
  echo "sanitize: the compiler compiling itself failed, reported or gave different output"; tail -5 "$TMP/self.log"; fail=1
else
  echo "sanitize: self-compile ok"
fi
[ "$fail" -eq 0 ] && echo "sanitize: ok"
exit $fail
