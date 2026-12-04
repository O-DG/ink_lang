#!/bin/sh
# Runs tests/cases through the native back end (`ink build --target=native`):
# machine code and an executable written by the compiler itself, with no C
# compiler. Each program's output must equal its `//> ` lines, and a `//trap: `
# line must appear in its error output (exit status 3).
#
#   sh tests/native.sh [name-filter]       exit status: 0 ok, 1 failed
#   NATIVE_FLAGS=--gc-stress sh tests/native.sh   collect garbage at every allocation
cd "$(dirname "$0")/.."
INK="${INK:-$(pwd)/build/ink}"
FILTER="$1"
TMP="${TMPDIR:-/tmp}/ink-native-$$"
mkdir -p "$TMP"
trap 'rm -rf "$TMP"' EXIT
EXE=""
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) EXE=".exe" ;; esac
pass=0; fail=0; skipped=0
for path in tests/cases/*.ink; do
  file=$(basename "$path"); name=${file%.ink}
  case "$file" in *"$FILTER"*) ;; *) continue ;; esac
  # the clock and the JavaScript harness's file system
  case "$file" in time.ink|modules.ink) skipped=$((skipped + 1)); continue ;; esac
  grep '^//>' "$path" | cut -c5- | tr -d '\r' > "$TMP/_expected.txt"
  grep '^//< ' "$path" | cut -c5- | tr -d '\r' > "$TMP/_stdin.txt"
  trap_text=$(grep '^//trap: ' "$path" | head -1 | cut -c9- | tr -d '\r')
  if ! (cd tests/cases && "$INK" build "$file" --target=native $NATIVE_FLAGS -o "$TMP/$name$EXE") > "$TMP/_build.log" 2>&1; then
    fail=$((fail + 1)); echo "FAIL $file: build failed"; head -3 "$TMP/_build.log"; continue
  fi
  (cd tests/cases && "$TMP/$name$EXE" < "$TMP/_stdin.txt" > "$TMP/_out.txt" 2> "$TMP/_err.txt"); status=$?
  tr -d '\r' < "$TMP/_out.txt" > "$TMP/_actual.txt"
  if [ -n "$trap_text" ]; then
    if [ $status -ne 3 ] || ! grep -qF "$trap_text" "$TMP/_err.txt"; then
      fail=$((fail + 1)); echo "FAIL $file: expected trap '$trap_text', status $status"; head -3 "$TMP/_err.txt"; continue
    fi
  elif [ $status -ne 0 ]; then
    fail=$((fail + 1)); echo "FAIL $file: exit status $status"; head -3 "$TMP/_err.txt"; continue
  fi
  if ! cmp -s "$TMP/_expected.txt" "$TMP/_actual.txt"; then
    fail=$((fail + 1)); echo "FAIL $file: output differs"; diff "$TMP/_expected.txt" "$TMP/_actual.txt" | head -6; continue
  fi
  pass=$((pass + 1))
done
echo "native: $pass passed, $fail failed, $skipped skipped"

# The compiler itself from the native back end, with no C compiler: it must produce the
# same C as the compiler it was built by, and reproduce itself byte for byte.
if [ -z "$FILTER" ] && [ -z "$NATIVE_FLAGS" ]; then
  if "$INK" build compiler/main.ink --target=native --no-sandbox -o "$TMP/inkx$EXE" > /dev/null \
     && "$TMP/inkx$EXE" build compiler/main.ink -o "$TMP/genx.c" > /dev/null \
     && "$INK" build compiler/main.ink -o "$TMP/gen.c" > /dev/null \
     && cmp -s "$TMP/genx.c" "$TMP/gen.c" \
     && "$TMP/inkx$EXE" build compiler/main.ink --target=native --no-sandbox -o "$TMP/inkx2$EXE" > /dev/null \
     && cmp -s "$TMP/inkx$EXE" "$TMP/inkx2$EXE"; then
    echo "native: the compiler built without C reproduces itself"
  else
    fail=$((fail + 1)); echo "FAIL native self-hosting"
  fi
fi
[ $fail -eq 0 ]
