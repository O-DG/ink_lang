#!/bin/sh
# Runs the test programs on other CPU architectures: every tests/cases program
# is compiled to C by build/ink, cross-compiled with zig for each target, and
# run under Docker's CPU emulation; output, traps and exit status must match the
# expectations in the test file. The compiler itself is cross-compiled too and
# must compile itself to exactly bootstrap/ink.c (s390x is big-endian).
#
#   ZIG=/path/to/zig tests/cross.sh [targets...]    (default: aarch64 s390x riscv64)
# Needs: build/ink, zig, docker (with emulation for foreign architectures).
cd "$(dirname "$0")/.."
ZIG="${ZIG:-zig}"
TARGETS="${*:-aarch64 s390x riscv64}"
OUT="$(pwd)/build/cross"
rm -rf "$OUT" && mkdir -p "$OUT"
INK="$(pwd)/build/ink"

# prepare: C files, expected output, stdin, expected trap
n=0
for path in tests/cases/*.ink; do
  file=$(basename "$path"); name=${file%.ink}
  case "$file" in time.ink|modules.ink) continue ;; esac
  (cd tests/cases && "$INK" build "$file" -o "$OUT/$name.c") > /dev/null || { echo "cross: ink build failed for $file"; exit 1; }
  grep '^//>' "$path" | cut -c5- | tr -d '\r' > "$OUT/$name.expected"
  grep '^//< ' "$path" | cut -c5- | tr -d '\r' > "$OUT/$name.stdin"
  grep '^//trap: ' "$path" | head -1 | cut -c9- | tr -d '\r' > "$OUT/$name.trap"
  n=$((n + 1))
done
for t in $TARGETS; do
  for c in "$OUT"/*.c; do
    name=$(basename "$c" .c)
    "$ZIG" cc -target "$t-linux-musl" -O1 -ffp-contract=off -static -o "$OUT/$name.$t" "$c" -lm 2> "$OUT/$name.$t.log" || { echo "cross: zig failed for $name ($t)"; head -3 "$OUT/$name.$t.log"; exit 1; }
  done
  "$ZIG" cc -target "$t-linux-musl" -O2 -ffp-contract=off -DINK_NO_SANDBOX -static -o "$OUT/ink.$t" build/ink.c -lm || exit 1
done
# 32-bit: a huge allocation must trap instead of wrapping its size
"$INK" build tests/cross/huge32.ink -o "$OUT/huge32.c" > /dev/null || exit 1
"$ZIG" cc -target x86-linux-musl -O1 -ffp-contract=off -static -o "$OUT/huge32.x86" "$OUT/huge32.c" -lm || exit 1

cat > "$OUT/run.sh" <<'EOF'
cd /work
fail=0
for t in $TARGETS; do
  pass=0
  for exp in /x/*.expected; do
    name=$(basename "$exp" .expected)
    "/x/$name.$t" < "/x/$name.stdin" > out.txt 2> err.txt; status=$?
    tr -d '\r' < out.txt > got.txt
    if [ -s got.txt ] && [ "$(tail -c 1 got.txt | wc -l)" -eq 0 ]; then echo >> got.txt; fi
    trap_text=$(cat "/x/$name.trap")
    ok=1
    cmp -s "$exp" got.txt || ok=0
    if [ -n "$trap_text" ]; then
      [ "$status" -eq 3 ] && grep -qF "runtime error: $trap_text" err.txt || ok=0
    else
      [ "$status" -eq 0 ] || ok=0
    fi
    if [ "$ok" -eq 1 ]; then pass=$((pass + 1)); else fail=1; echo "FAIL $name on $t (status $status)"; diff "$exp" got.txt | head -4; head -2 err.txt; fi
  done
  "/x/ink.$t" build compiler/main.ink -o self.c > /dev/null 2>&1 && cmp -s self.c bootstrap/ink.c && self="compiler reproduces itself" || { self="COMPILER OUTPUT DIFFERS"; fail=1; }
  echo "$t: $pass programs passed; $self"
done
"/x/huge32.x86" > out.txt 2> err.txt; status=$?
if [ "$status" -eq 3 ] && grep -q "runtime error: out of memory" err.txt && grep -q "^before: victim-string-one" out.txt; then echo "x86 (32-bit): huge allocation traps"; else fail=1; echo "FAIL x86 (32-bit) huge allocation: status $status"; head -2 out.txt err.txt; fi
exit $fail
EOF
MSYS_NO_PATHCONV=1 docker run --rm --network none -e TARGETS="$TARGETS" -v "$OUT:/x:ro" -v "$(pwd):/src:ro" emscripten/emsdk:3.1.74 \
  sh -c 'cp -r /src /work && sh /x/run.sh'
